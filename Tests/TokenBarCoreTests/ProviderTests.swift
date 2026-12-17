import Darwin
import Foundation
import Security
import Synchronization
import Testing
@testable import TokenBarCore

private func withTemporaryDirectory<T>(_ body: (URL) async throws -> T) async throws -> T {
    let directory = FileManager.default.temporaryDirectory.appending(path: "TokenBar-tests-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer {
        do { try FileManager.default.removeItem(at: directory) }
        catch { Issue.record("清理测试目录失败：\(error)") }
    }
    return try await body(directory)
}

private let auth = #"{"tokens":{"access_token":"fixture-access","account_id":"fixture-account"}}"#

private func chat(_ json: String, status: Int = 200, authenticated: Bool = true) async throws -> ProviderSnapshot {
    try await withTemporaryDirectory { directory in
        let path = directory.appending(path: "auth.json")
        if authenticated { try Data(auth.utf8).write(to: path) }
        return await ChatGPTProvider(authURL: path, http: QuotaHTTP { request in
            #expect(authenticated)
            #expect(request.url?.absoluteString == "https://chatgpt.com/backend-api/wham/usage")
            #expect(request.httpMethod == "GET")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-access")
            #expect(request.value(forHTTPHeaderField: "ChatGPT-Account-Id") == "fixture-account")
            #expect(request.value(forHTTPHeaderField: "User-Agent") == "TokenBar/1.0")
            #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
            return (Data(json.utf8), status)
        }).fetchSnapshot()
    }
}

@Test func proUsage() async throws {
    let snapshot = try await chat("""
    {"email":"dev@example.invalid","plan_type":"pro",
     "rate_limit":{"allowed":true,"limit_reached":false,
       "primary_window":{"used_percent":22.5,"limit_window_seconds":604800,"reset_at":1800000000},"secondary_window":null},
     "credits":{"has_credits":false,"unlimited":false,"balance":"0"},
     "model_usage":{"o3":{"available":false,"available_at":1800000000}}}
    """)
    #expect(snapshot.status == .connected)
    #expect(snapshot.planTitle == "ChatGPT Pro")
    #expect(snapshot.accountLabel == "dev@example.invalid")
    #expect(snapshot.windows.count == 1)
    #expect(snapshot.primaryWindow?.label == "7 天配额")
    #expect(snapshot.primaryWindow?.resetAt == Date(timeIntervalSince1970: 1_800_000_000))
    #expect(snapshot.headlineRemainingPercent == 77.5)
    #expect(snapshot.creditBalance == "0")
    #expect(snapshot.modelStatuses.first?.available == false)
}

@Test func plusUsage() async throws {
    let snapshot = try await chat("""
    {"plan_type":"plus","rate_limit":{
    "primary_window":{"used_percent":5,"limit_window_seconds":18000,"reset_after_seconds":900},
    "secondary_window":{"used_percent":57,"limit_window_seconds":604800}},
    "additional_rate_limits":[{"id":"extra","title":"附加额度","primary_window":{"used_percent":98,"limit_window_seconds":86400}}],
    "code_review_rate_limit":{"primary_window":{"used_percent":100}},
    "credits":{"balance":12.5}}
    """)
    #expect(snapshot.planTitle == "ChatGPT Plus")
    #expect(snapshot.windows.map(\.id) == ["primary", "secondary", "additional.extra.primary", "code_review"])
    #expect(snapshot.windows.first?.label == "5 小时窗口")
    #expect(snapshot.windows.first?.resetAt == snapshot.fetchedAt.addingTimeInterval(900))
    let extra = try #require(snapshot.windows.first { $0.id == "additional.extra.primary" })
    #expect(extra.label.contains("24 小时窗口"))
    #expect(snapshot.primaryWindow?.id == "secondary")
    #expect(snapshot.headlineRemainingPercent == 43)
    #expect(snapshot.creditBalance == "12.5")
}

@Test(arguments: [(401, "登录"), (403, "权限"), (429, "频繁"), (500, "暂时")])
func chatHTTPFailures(example: (Int, String)) async throws {
    let snapshot = try await chat(auth, status: example.0)
    #expect(snapshot.status == (example.0 == 401 ? .needsAuth : .error))
    let message = try #require(snapshot.statusMessage)
    #expect(message.contains(example.1))
    #expect(!message.contains("fixture"))
}

@Test func chatChecksAllLimitsAndSkipsMalformedEntries() async throws {
    let result = try await chat(#"""
    {"rate_limit":{"allowed":false,"primary_window":{"used_percent":140},"secondary_window":{"used_percent":42}},
     "additional_rate_limits":[null, "bad", {"id":"a","limit_reached":true,"rate_limit":{
        "primary_window":{"used_percent":18},"secondary_window":{"used_percent":75}}},
        {"id":"b","rate_limit":{"allowed":false,"primary_window":{"used_percent":50}}},
        {"id":"c","primary_window":{"used_percent":-1},"secondary_window":{"used_percent":true}}],
     "code_review_rate_limit":{"allowed":false,"primary_window":{"used_percent":30},"secondary_window":{"used_percent":78}}}
    """#)
    #expect(result.windows.map(\.usedPercent) == [42, 18, 75, 50, 30, 78])
    #expect(result.windows.map(\.isLimitReached) == [true, false, true, true, false, true])
    #expect(result.headlineRemainingPercent == 0)
    #expect(Set(result.windows.map(\.id)).count == 6)
    let roundoff = try await chat(#"""
    {"rate_limit":{"primary_window":{"used_percent":100.00000001},"secondary_window":{"used_percent":-0.00000001}}}
    """#)
    #expect(roundoff.windows.map(\.usedPercent) == [100, 0])
}

@Test func chatRejectsOversizedCredentialsAndResponses() async throws {
    try await withTemporaryDirectory { directory in
        let url = directory.appending(path: "large.json")
        var file = Data(auth.utf8)
        file.append(Data(repeating: 32, count: 1_048_576))
        try file.write(to: url)
        let provider = ChatGPTProvider(authURL: url, http: QuotaHTTP { _ in
            Issue.record("超限凭证不应发送请求")
            return (Data("{}".utf8), 200)
        })
        #expect(await provider.fetchSnapshot().status == .error)
    }
    let result = try await chat("{}" + String(repeating: " ", count: 4 * 1_048_576))
    #expect(result.status == .error)
    #expect(result.statusMessage?.contains("过大") == true)
}

@Test func missingAndChangedChatData() async throws {
    #expect(try await chat("", authenticated: false).status == .needsAuth)
    let result = try await chat(#"{"rate_limit":{"primary_window":{"used_percent":"changed"}},"credits":{"balance":null}}"#)
    #expect(result.status == .degraded)
    #expect(result.windows.isEmpty)
    #expect(try await chat("[]").status == .error)
}

private actor Requests {
    var paths: [String] = []
    func record(_ path: String) { paths.append(path) }
}

@Test func localProjectAndQuota() async throws {
    try await withTemporaryDirectory { directory in
        let path = directory.appending(path: "creds")
        try Data(#"{"access_token":"fixture-gemini","refresh_token":"unused"}"#.utf8).write(to: path)
        let requests = Requests()
        let provider = GeminiLocalProvider(credentialURLs: [path], antigravityURL: directory, keychain: nil, http: QuotaHTTP { request in
            #expect(request.httpMethod == "POST")
            #expect(request.url?.host == "cloudcode-pa.googleapis.com")
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-gemini")
            let method = try #require(request.url?.lastPathComponent)
            await requests.record(method)
            let body = try JSONDecoder().decode([String: String].self, from: request.httpBody ?? Data())
            if method == "v1internal:loadCodeAssist" {
                #expect(body.isEmpty)
                return (Data(#"{"cloudaicompanionProject":"project-test"}"#.utf8), 200)
            }
            #expect(method == "v1internal:retrieveUserQuota")
            #expect(body == ["project": "project-test"])
            return (Data("""
            {"buckets":[{"modelId":"gemini-pro","remainingFraction":0.8},
              {"modelId":"gemini-pro-preview","remainingFraction":0.25,"resetTime":"2027-01-01T12:34:56.789Z"},
              {"modelId":"gemini-flash","remainingFraction":0,"resetTime":"2027-01-01T12:34:56Z"},
              {"modelId":"bad","remainingFraction":"unknown"}]}
            """.utf8), 200)
        })
        let snapshot = await provider.fetchSnapshot()
        #expect(snapshot.status == .connected)
        #expect(snapshot.windows.map(\.label) == ["Gemini Pro", "Gemini Flash"])
        #expect(snapshot.windows.first?.remainingPercent == 25)
        #expect(snapshot.windows.first?.resetAt == Date(timeIntervalSince1970: 1_798_806_896.789))
        #expect(snapshot.modelStatuses.count == 3)
        #expect(snapshot.modelStatuses.last?.available == false)
        #expect(snapshot.modelStatuses.last?.availableAt == Date(timeIntervalSince1970: 1_798_806_896))
        _ = await provider.fetchSnapshot()
        #expect(await requests.paths == ["v1internal:loadCodeAssist", "v1internal:retrieveUserQuota", "v1internal:retrieveUserQuota"])
    }
}

@Test func localMissingCredentials() async throws {
    try await withTemporaryDirectory { directory in
        let missing = directory.appending(path: "missing")
        for antigravity in [directory, missing] {
            let provider = GeminiLocalProvider(credentialURLs: [missing], antigravityURL: antigravity, keychain: nil,
                                              http: QuotaHTTP { _ in Issue.record("意外的网络请求"); return (Data(), 500) })
            let snapshot = await provider.fetchSnapshot()
            #expect(snapshot.status == .needsAuth)
            #expect(snapshot.statusMessage?.contains("antigravity") == (antigravity == directory))
            #expect(snapshot.statusMessage?.contains("Google 登录") == true)
        }
    }
}

@Test func localQuotaWithoutProject() async throws {
    try await withTemporaryDirectory { directory in
        let path = directory.appending(path: "creds")
        try Data(#"{"access_token":"fixture"}"#.utf8).write(to: path)
        let provider = GeminiLocalProvider(credentialURLs: [path], antigravityURL: directory, keychain: nil, http: QuotaHTTP { request in
            #expect(String(data: request.httpBody ?? Data(), encoding: .utf8) == "{}")
            if request.url?.lastPathComponent == "v1internal:loadCodeAssist" { return (Data(), 503) }
            return (Data(#"{"buckets":[{"modelId":"gemini-flash","remainingFraction":1}]}"#.utf8), 200)
        })
        #expect(await provider.fetchSnapshot().headlineRemainingPercent == 100)
    }
}

@Test func antigravityUsageParsingAndUntouchedEpoch() async throws {
    let payload = """
    {"conversation_id":"","status":"SUCCESS","command":{"name":"usage","data":{"groups":[
      {"name":"Claude and GPT models","description":"Models within this group: Claude Opus 5.5, Claude Sonnet 5.5","buckets":[
        {"id":"3p-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"},
        {"id":"3p-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"}
      ]},
      {"name":"Gemini Models","description":"Models within this group: Gemini 4 Neon, Gemini 4 Carbon","buckets":[
        {"id":"gemini-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":0.82,"reset_time":"2026-12-09T14:38:24Z"},
        {"id":"gemini-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":0.73,"reset_time":"2026-12-04T08:17:46Z"}
      ]}
    ]}}}
    """
    let snapshot = AntigravityUsageParser.parse(stdout: Data(payload.utf8), sourceDescription: "Antigravity CLI (~/.local/bin/agy)")
    #expect(snapshot.provider == .antigravity)
    #expect(snapshot.status == .connected)
    #expect(snapshot.planTitle == "反重力 · 5h / 周配额")
    #expect(snapshot.windows.map(\.id) == ["gemini-5h", "gemini-weekly", "3p-5h", "3p-weekly"])
    let fiveHour = try #require(snapshot.windows.first { $0.id == "gemini-5h" })
    let weekly = try #require(snapshot.windows.first { $0.id == "gemini-weekly" })
    let untouched = try #require(snapshot.windows.first { $0.id == "3p-5h" })
    #expect(fiveHour.label == "Gemini · 5 小时")
    #expect(fiveHour.windowDurationSeconds == 18_000)
    #expect(fiveHour.resetAt == Date(timeIntervalSince1970: 1_796_372_266))
    #expect(abs(fiveHour.remainingPercent - 73) < 0.01)
    #expect(weekly.windowDurationSeconds == 604_800)
    // Untouched 1970-01-01 epoch sentinel should become nil resetAt with clean fallback label
    #expect(untouched.resetAt == nil)
    #expect(untouched.resetTextFallback == "未使用 · 满额")
    #expect(abs((snapshot.headlineRemainingPercent ?? 0) - 73) < 0.01)
    #expect(snapshot.modelStatuses.map(\.modelName) == ["Gemini 4 Neon", "Gemini 4 Carbon", "Claude Opus 5.5", "Claude Sonnet 5.5"])
    #expect(snapshot.modelStatuses.allSatisfy { $0.available })
}

@Test func antigravityProviderMissingBinaryAndAuthError() async throws {
    try await withTemporaryDirectory { directory in
        let missing = directory.appending(path: "missing-agy")

        let missingProvider = AntigravityProvider(
            customCLIPath: "",
            searchPaths: [missing],
            environment: [:],
            runner: { _, _, _, _ in
                Issue.record("不应调用不存在的二进制")
                return AntigravityCLIOutput(exitCode: 0, stdout: Data(), stderr: Data())
            }
        )
        #expect(await missingProvider.fetchSnapshot().status == .needsAuth)

        let fakeBinary = directory.appending(path: "agy")
        try Data("#!/bin/sh\n".utf8).write(to: fakeBinary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeBinary.path)

        let authFailProvider = AntigravityProvider(
            customCLIPath: fakeBinary.path,
            searchPaths: [],
            environment: [:],
            runner: { exe, args, env, _ in
                #expect(exe == fakeBinary.resolvingSymlinksInPath())
                #expect(args == ["-p", "/usage", "--output-format", "json", "--print-timeout", "30s"])
                #expect(env["AGY_CLI_DISABLE_AUTO_UPDATE"] == "true")
                return AntigravityCLIOutput(exitCode: 1, stdout: Data(), stderr: Data("Error: please sign in first".utf8))
            }
        )
        let authSnapshot = await authFailProvider.fetchSnapshot()
        #expect(authSnapshot.status == .needsAuth)
        #expect(authSnapshot.statusMessage?.contains("登录") == true)
    }
}

private func runShell(_ script: String, marker: URL? = nil, timeout: TimeInterval) async throws -> AntigravityCLIOutput {
    try await AntigravityProvider.liveRun(executableURL: URL(filePath: "/bin/sh"),
                                          arguments: ["-c", script, "fixture", marker?.path ?? ""],
                                          environment: ["PATH": "/usr/bin:/bin"], timeoutSeconds: timeout)
}

private func expectExited(_ pid: pid_t) async throws {
    let deadline = ContinuousClock.now + .seconds(1)
    while kill(pid, 0) == 0 && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(kill(pid, 0) == -1 && errno == ESRCH)
}

@Test func antigravityDescendantHoldsPipeAfterParentExit() async throws {
    try await withTemporaryDirectory { directory in
        let marker = directory.appending(path: "child")
        let start = ContinuousClock.now
        let result = try await runShell(#"""
        (trap '' TERM; exec /bin/sleep 5) &
        echo "$!" > "$1"
        printf '%s' "$PWD"
        exit 0
        """#, marker: marker, timeout: 0.5)
        #expect(result.timedOut)
        #expect(start.duration(to: .now) < .seconds(2))
        let pid = try #require(pid_t(String(contentsOf: marker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        try await expectExited(pid)
        let workDir = String(decoding: result.stdout, as: UTF8.self)
        #expect(workDir.contains("TokenBar-agy-"))
        #expect(!FileManager.default.fileExists(atPath: workDir))
    }
}

@Test(arguments: [true, false])
func antigravityForcesExitWhenTermIgnored(cancel: Bool) async throws {
    try await withTemporaryDirectory { directory in
        let marker = directory.appending(path: "pid")
        let start = ContinuousClock.now
        let task = Task {
            try await runShell(#"trap '' TERM; printf '%s\n' "$$" > "$1.tmp" && mv "$1.tmp" "$1"; exec /bin/sleep 5"#,
                               marker: marker, timeout: cancel ? 10 : 0.5)
        }
        defer { task.cancel() }
        var parsedPID: pid_t?
        while parsedPID == nil && ContinuousClock.now < start + .seconds(2) {
            if let text = try? String(contentsOf: marker, encoding: .utf8),
               let value = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                parsedPID = value
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        let pid = try #require(parsedPID)
        if cancel {
            task.cancel()
            await #expect(throws: CancellationError.self) { try await task.value }
        } else {
            let result = try await task.value
            #expect(result.timedOut)
            #expect(result.exitCode != 0)
        }
        #expect(start.duration(to: .now) < .seconds(2))
        try await expectExited(pid)
    }
}

@Test func antigravityDrainsBothStreamsPastLimit() async throws {
    let output = try await runShell("""
    /bin/dd if=/dev/zero bs=65536 count=32 2>/dev/null &
    /bin/dd if=/dev/zero bs=65536 count=32 >&2 2>/dev/null
    wait
    """, timeout: 5)
    #expect(!output.timedOut)
    #expect(output.exitCode == 0)
    #expect(output.stdout.count == 1_048_576)
    #expect(output.stderr.count == 1_048_576)
}

@Test func antigravityPrecancelledNeverStarts() async throws {
    try await withTemporaryDirectory { directory in
        let marker = directory.appending(path: "started")
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await runShell(#"echo started > "$1""#, marker: marker, timeout: 3)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }
}

private let sampleUsage = #"""
{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
    {"id":"stable","name":"Gemini Standard","buckets":[{"window":"daily","remaining_fraction":0.5}]}
]}}}
"""#

@Test func antigravityPathAndEnvironment() async throws {
    try await withTemporaryDirectory { directory in
        let binary = directory.appending(path: "agy")
        try Data("#!/bin/sh\n".utf8).write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        let link = directory.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: binary)
        let badLink = directory.appending(path: "dir")
        try FileManager.default.createSymbolicLink(at: badLink, withDestinationURL: directory)
        let relative = String(repeating: "../", count: FileManager.default.currentDirectoryPath.split(separator: "/").count)
            + directory.path.dropFirst()
        let env = ["PATH": "\(relative):.::/usr/bin:\(directory.path)", "HOME": directory.path,
                   "LANG": "C", "LC_TIME": "C", "HTTPS_PROXY": "https://proxy.invalid", "no_proxy": "localhost",
                   "AGY_CLI_DISABLE_AUTO_UPDATE": "false", "ANTIGRAVITY_CLI_PATH": "relative/agy",
                   "API_TOKEN": "fixture-secret", "DYLD_INSERT_LIBRARIES": "fixture-library", "SSH_AUTH_SOCK": "fixture-socket"]
        let run: AntigravityProvider.CommandRunner = { executable, _, child, _ in
            #expect(executable.resolvingSymlinksInPath() == binary.resolvingSymlinksInPath())
            #expect(Set(child.keys) == ["PATH", "HOME", "LANG", "LC_TIME", "HTTPS_PROXY", "no_proxy", "AGY_CLI_DISABLE_AUTO_UPDATE"])
            #expect(child["AGY_CLI_DISABLE_AUTO_UPDATE"] == "true")
            #expect(child["PATH"]?.split(separator: ":", omittingEmptySubsequences: false).allSatisfy { $0.hasPrefix("/") } == true)
            return .init(exitCode: 0, stdout: Data(sampleUsage.utf8), stderr: Data())
        }
        let explicit = AntigravityProvider(customCLIPath: link.path, searchPaths: [directory], environment: env, runner: run)
        #expect(await explicit.fetchSnapshot().status == .connected)
        let fallback = AntigravityProvider(customCLIPath: "", searchPaths: [directory, badLink], environment: env, runner: run)
        #expect(await fallback.fetchSnapshot().status == .connected)
        for candidates in [[directory], [badLink], [URL(filePath: "\(relative)/agy")], []] {
            let rejected = AntigravityProvider(customCLIPath: "", searchPaths: candidates,
                                               environment: ["PATH": relative]) { _, _, _, _ in
                Issue.record("相对目录和非普通文件不能执行")
                return .init(exitCode: 0, stdout: Data(), stderr: Data())
            }
            #expect(await rejected.fetchSnapshot().status == .needsAuth)
        }
    }
}

@Test func antigravityScansUsageAmidLogsAndEscapes() throws {
    let log = #"""
    starting {invalid log} {"elapsed":"401ms","msg":"quoted \" { } \\"}
    {"command":{"name":"other","data":{"groups":[]}}}
    \#(sampleUsage)
    {"status":"SUCCESS","message":"done }"}
    """#
    let snapshot = AntigravityUsageParser.parse(stdout: Data(log.utf8))
    #expect(snapshot.status == .connected)
    #expect(snapshot.primaryWindow?.remainingPercent == 50)
    #expect(snapshot.planTitle == "反重力 · 24h 配额")
    #expect(AntigravityUsageParser.parse(stdout: Data(sampleUsage.utf8), exitCode: 7).status == .error)
}

@Test(arguments: [
    ("latency 1401ms", false), ("elapsed: 401 ms", false), ("oauth credentials loaded", false),
    ("login latency: 3ms", false), ("not authenticated", true), ("unauthorized", true),
    ("HTTP 401", true), ("Error: please log in", true), ("login required", true)
])
func antigravityAuthContext(example: (String, Bool)) {
    let result = AntigravityUsageParser.parse(stdout: Data(), stderr: Data(example.0.utf8), exitCode: 1)
    #expect(result.status == (example.1 ? .needsAuth : .error))
}

@Test func antigravityExhaustionRecoveryAndStableIDs() throws {
    let payload = #"""
    {"command":{"data":{"groups":[
        {"id":"group-a","name":"Gemini A","description":"Models: A","buckets":[
            {"id":"same","window":"5h","remaining_fraction":0,"reset_time":"2027-01-01T00:00:00Z"},
            {"id":"same","window":"weekly","remaining_fraction":0,"reset_time":"2027-01-02T00:00:00Z"}]},
        {"id":"group-b","name":"Gemini B","description":"Models: B","buckets":[null,
            {"id":"same","window":"5h","remaining_fraction":0,"reset_time":"2027-01-01T00:00:00Z"},
            {"id":"same","window":"5h","remaining_fraction":0}]},
        {"id":"empty","description":"Models: C","buckets":[{"remaining_fraction":2}]}
    ]}}}
    """#
    let result = AntigravityUsageParser.parse(stdout: Data(payload.utf8))
    #expect(result.windows.count == 4)
    #expect(Set(result.windows.map(\.id)).count == 4)
    let a = try #require(result.modelStatuses.first { $0.id == "A" })
    let b = try #require(result.modelStatuses.first { $0.id == "B" })
    #expect(!a.available && a.availableAt == Date(timeIntervalSince1970: 1_798_848_000))
    #expect(!b.available && b.availableAt == nil)
    #expect(!result.modelStatuses.contains { $0.id == "C" && $0.available })
    let renamed = payload.replacingOccurrences(of: "Gemini A", with: "Gemini Alpha")
        .replacingOccurrences(of: "same", with: "different")
    #expect(AntigravityUsageParser.parse(stdout: Data(renamed.utf8)).windows.map(\.id) == result.windows.map(\.id))
}

@Test(arguments: [401, 403, 429, -999])
func localProjectDiscoveryStopsOnDefinitiveFailure(status: Int) async throws {
    try await withTemporaryDirectory { directory in
        let url = directory.appending(path: "fixture")
        try Data(#"{"access_token":"fixture-access"}"#.utf8).write(to: url)
        let requests = Requests()
        let provider = GeminiLocalProvider(credentialURLs: [url], antigravityURL: directory, keychain: nil,
                                           http: QuotaHTTP { request in
            await requests.record(try #require(request.url?.lastPathComponent))
            if status == -999 { throw CancellationError() }
            return (Data(auth.utf8), status)
        })
        let snapshot = await provider.fetchSnapshot()
        #expect(await requests.paths == ["v1internal:loadCodeAssist"])
        #expect(snapshot.status == (status == 401 ? .needsAuth : .error))
        #expect(snapshot.statusMessage?.contains("fixture") == false)
        if status == -999 { #expect(snapshot.statusMessage?.contains("取消") == true) }
    }
}

@Test func localSkipsOnlyInvalidBuckets() async throws {
    try await withTemporaryDirectory { directory in
        let url = directory.appending(path: "fixture")
        try Data(#"{"access_token":"fixture-access"}"#.utf8).write(to: url)
        let provider = GeminiLocalProvider(credentialURLs: [url], antigravityURL: directory, keychain: nil,
                                           http: QuotaHTTP { _ in
            (Data(#"""
            {"buckets":[null,7,{"modelId":"gemini-pro","remainingFraction":0.75},
                {"modelId":"negative","remainingFraction":-0.2},{"modelId":"large","remainingFraction":1.1},
                {"modelId":"bool","remainingFraction":true},{"modelId":"gemini-flash","remainingFraction":0}]}
            """#.utf8), 200)
        })
        let result = await provider.fetchSnapshot()
        #expect(result.windows.map(\.remainingPercent) == [75, 0])
        #expect(result.modelStatuses.map(\.modelName) == ["gemini-pro", "gemini-flash"])
    }
}

@Test func localInvalidProjectRediscoveredOnlyOnceAndAuthClearsCache() async throws {
    try await withTemporaryDirectory { directory in
        let url = directory.appending(path: "fixture")
        try Data(#"{"access_token":"fixture-access"}"#.utf8).write(to: url)
        let requests = Requests()
        let provider = GeminiLocalProvider(credentialURLs: [url], antigravityURL: directory, keychain: nil,
                                           http: QuotaHTTP { request in
            let method = try #require(request.url?.lastPathComponent)
            let body = try JSONDecoder().decode([String: String].self, from: request.httpBody ?? Data())
            if method == "v1internal:loadCodeAssist" {
                await requests.record("discover")
                let n = await requests.paths.count
                return (Data(#"{"cloudaicompanionProject":{"id":"p\#(n)"}}"#.utf8), 200)
            }
            await requests.record(body["project"] ?? "none")
            switch await requests.paths.count {
            case 3, 5: return (Data(), 404)
            case 7: return (Data(), 401)
            default: return (Data(#"{"buckets":[{"modelId":"test","remainingFraction":1}]}"#.utf8), 200)
            }
        })
        #expect(await provider.fetchSnapshot().status == .connected)
        #expect(await provider.fetchSnapshot().status == .error)
        #expect(await requests.paths == ["discover", "p1", "p1", "discover", "p4"])
        #expect(await provider.fetchSnapshot().status == .needsAuth)
        #expect(await provider.fetchSnapshot().status == .connected)
        try Data(#"{"access_token":"fixture-new"}"#.utf8).write(to: url)
        #expect(await provider.fetchSnapshot().status == .connected)
        try Data(#"{"access_token":"fixture-new","expiry_date":1}"#.utf8).write(to: url)
        #expect(await provider.fetchSnapshot().status == .needsAuth)
        try Data(#"{"access_token":"fixture-new"}"#.utf8).write(to: url)
        #expect(await provider.fetchSnapshot().status == .connected)
        #expect(await requests.paths.suffix(8) == ["discover", "p6", "discover", "p8", "discover", "p10", "discover", "p12"])
    }
}

private final class QuotaFixtureProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let limited = url.path == "/limited"
        let headers = limited ? ["Retry-After": "37"] : url.path == "/advertised" ? ["Content-Length": "4194305"] : [:]
        let response = HTTPURLResponse(url: url, statusCode: limited ? 429 : 200, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{}".utf8))
        if url.path == "/chunked" {
            client?.urlProtocol(self, didLoad: Data(repeating: 32, count: 4_194_304))
        }
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Test func httpLimitsTheStreamAndHonorsRetryAfter() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [QuotaFixtureProtocol.self]
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }
    let http = QuotaHTTP.streaming(session: session)
    let baseURL = try #require(URL(string: "https://quota.invalid/"))
    let json = try await http.request(baseURL, token: "fixture")
    #expect(json.isEmpty)
    for path in ["advertised", "chunked", "limited"] {
        let expected: QuotaHTTPError = path == "limited" ? .rateLimited(retryAfter: 37) : .tooLarge
        do {
            _ = try await http.request(baseURL.appending(path: path), token: "fixture")
            Issue.record("意外接受了 \(path) 响应")
        } catch {
            #expect(error == expected)
        }
    }
    let now = Date(timeIntervalSince1970: 1_798_848_000)
    #expect(QuotaHTTP.retryDelay("Sat, 02 Jan 2027 00:00:30 GMT", now: now) == 30)
    #expect(QuotaHTTP.retryDelay("Fri, 01 Jan 2027 00:00:00 GMT", now: now) == 0)
    #expect(QuotaHTTP.retryDelay("-1") == nil)
    #expect(QuotaHTTP.retryDelay("private-information") == nil)
}

@Test func httpTransportFailuresAndMalformedRepliesAreSanitized() async throws {
    let url = try #require(URL(string: "https://quota.invalid/"))
    let errors: [(QuotaHTTP, QuotaHTTPError)] = [
        (QuotaHTTP { _ in throw URLError(.timedOut) }, .timedOut),
        (QuotaHTTP { _ in throw URLError(.cancelled) }, .cancelled),
        (QuotaHTTP { _ in throw CancellationError() }, .cancelled),
        (QuotaHTTP { _ in throw NSError(domain: "fixture-secret", code: -999) }, .network),
        (QuotaHTTP { _ in (Data("fixture-secret".utf8), 200) }, .invalidResponse),
        (QuotaHTTP { _ in (Data(), 500) }, .server(500)),
        (QuotaHTTP { _ in (Data(), 408) }, .timedOut),
        (QuotaHTTP { _ in (Data(), 302) }, .status(302))
    ]
    for (http, expected) in errors {
        do {
            _ = try await http.request(url, token: "fixture-secret")
            Issue.record("意外接受了失败响应")
        } catch {
            #expect(error == expected)
            #expect(!error.message.contains("fixture"))
        }
    }
}

@Test func credentialsAcceptOnlyBoundedRegularFiles() async throws {
    try await withTemporaryDirectory { directory in
        let fifo = directory.appending(path: "fifo")
        try #require(mkfifo(fifo.path, 0o600) == 0)
        for url in [directory, fifo] {
            #expect(throws: CredentialFileError.unreadable) { try readCredential(at: url) }
        }
        let url = directory.appending(path: "limit")
        try Data(repeating: 32, count: 1_048_576).write(to: url)
        #expect(try readCredential(at: url).count == 1_048_576)
        try Data(repeating: 32, count: 1_048_577).write(to: url)
        #expect(throws: CredentialFileError.tooLarge) { try readCredential(at: url) }
    }
}

private final class KeychainFixture: KeychainBackend {
    struct State {
        var status: OSStatus = errSecSuccess
        var data: Data? = Data("fixture-keychain".utf8)
        var updates: [OSStatus] = []
        var addStatus: OSStatus = errSecSuccess
        var calls: [String] = []
        var writers = 0
        var peak = 0
    }
    let state = Mutex(State())

    func read(_ query: [String: Any]) -> (OSStatus, Data?) {
        #expect(query[kSecUseDataProtectionKeychain as String] == nil)
        return state.withLock {
            $0.calls.append("read")
            return ($0.status, $0.data)
        }
    }

    func update(_ query: [String: Any], values: [String: Any]) -> OSStatus {
        #expect(query[kSecUseDataProtectionKeychain as String] == nil)
        let status = state.withLock {
            $0.calls.append("update")
            $0.writers += 1
            $0.peak = max($0.peak, $0.writers)
            return $0.updates.isEmpty ? errSecSuccess : $0.updates.removeFirst()
        }
        Thread.sleep(forTimeInterval: 0.005)
        state.withLock {
            if status == errSecSuccess { $0.data = values[kSecValueData as String] as? Data }
            $0.writers -= 1
        }
        return status
    }

    func add(_ item: [String: Any]) -> OSStatus {
        #expect(item[kSecUseDataProtectionKeychain as String] == nil)
        return state.withLock {
            $0.calls.append("add")
            return $0.addStatus
        }
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        #expect(query[kSecUseDataProtectionKeychain as String] == nil)
        return state.withLock {
            $0.calls.append("delete")
            return $0.status
        }
    }
}

@Test func keychainDuplicateInsertRetriesUpdateOnlyOnce() throws {
    let backend = KeychainFixture()
    let store = KeychainStore(service: UUID().uuidString, backend: backend)
    backend.state.withLock {
        $0.updates = [errSecItemNotFound, errSecSuccess]
        $0.addStatus = errSecDuplicateItem
    }
    try store.saveToken("  fixture-new  ")
    #expect(backend.state.withLock { $0.calls } == ["update", "add", "update"])
    #expect(try store.readToken() == "fixture-new")
    backend.state.withLock {
        $0.calls = []
        $0.updates = [errSecItemNotFound, errSecAuthFailed]
    }
    #expect(throws: KeychainError.denied) { try store.saveToken("another") }
    #expect(backend.state.withLock { $0.calls } == ["update", "add", "update"])
    backend.state.withLock { $0.status = errSecItemNotFound }
    #expect(try store.readToken() == nil)
    try store.deleteToken()
}

@Test func keychainSerializesWritesAcrossInstances() {
    let backend = KeychainFixture()
    let service = UUID().uuidString
    DispatchQueue.concurrentPerform(iterations: 12) { index in
        do { try KeychainStore(service: service, backend: backend).saveToken("fixture-\(index)") }
        catch { Issue.record("并发保存失败") }
    }
    #expect(backend.state.withLock { $0.calls.count } == 12)
    #expect(backend.state.withLock { $0.peak } == 1)
}

@Test(arguments: [(errSecUserCanceled, KeychainError.cancelled), (errSecAuthFailed, .denied),
                  (errSecMissingEntitlement, .denied), (errSecInteractionNotAllowed, .locked),
                  (errSecDecode, .corrupted), (errSecNotAvailable, .unavailable)])
func keychainStatusIsReportedToGemini(example: (OSStatus, KeychainError)) async throws {
    try await withTemporaryDirectory { directory in
        let backend = KeychainFixture()
        backend.state.withLock { $0.status = example.0 }
        let store = KeychainStore(service: UUID().uuidString, backend: backend)
        #expect(throws: example.1) { try store.readToken() }
        let provider = GeminiLocalProvider(credentialURLs: [], antigravityURL: directory, keychain: store,
                                           http: QuotaHTTP { _ in Issue.record("凭证不可用时禁止请求"); return (Data(), 500) })
        let snapshot = await provider.fetchSnapshot()
        #expect(snapshot.status == .error)
        #expect(snapshot.statusMessage == example.1.message)
        #expect(snapshot.statusMessage?.contains("解锁") == (example.1 == .locked))
    }
}

@Test func keychainRejectsCorruptData() {
    let backend = KeychainFixture()
    let store = KeychainStore(service: UUID().uuidString, backend: backend)
    for data in [nil, Data([0xff]), Data("  ".utf8)] {
        backend.state.withLock { $0.data = data }
        #expect(throws: KeychainError.corrupted) { try store.readToken() }
    }
}

@Test func localMissingCustomFileNeverFallsBackToKeychain() async throws {
    try await withTemporaryDirectory { directory in
        let backend = KeychainFixture()
        let store = KeychainStore(service: UUID().uuidString, backend: backend)
        let provider = GeminiLocalProvider(credentialURLs: [], customPath: directory.appending(path: "missing").path,
                                           antigravityURL: directory, keychain: store,
                                           http: QuotaHTTP { _ in Issue.record("禁止切换账号"); return (Data(), 500) })
        #expect(await provider.fetchSnapshot().status == .error)
        #expect(backend.state.withLock { $0.calls.isEmpty })
        let standard = GeminiLocalProvider(credentialURLs: [], antigravityURL: directory, keychain: store,
                                           http: QuotaHTTP { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-keychain")
            return (Data(#"{"buckets":[{"modelId":"test","remainingFraction":1}]}"#.utf8), 200)
        })
        #expect(await standard.fetchSnapshot().status == .connected)
        #expect(backend.state.withLock { $0.calls } == ["read"])
    }
}

@Test func antigravityExitAndDrainShareTheDeadline() async throws {
    let normal = try await runShell(#"if read line; then exit 1; fi; printf result; printf warning >&2; exit 37"#, timeout: 2)
    #expect(normal.exitCode == 37)
    #expect(normal.stdout == Data("result".utf8))
    #expect(normal.stderr == Data("warning".utf8))
    #expect(!normal.timedOut)
    let started = ContinuousClock.now
    let blocked = try await runShell("exec 1>&- 2>&-; trap '' TERM; exec /bin/sleep 5", timeout: 0.4)
    #expect(blocked.timedOut && blocked.stdout.isEmpty && blocked.stderr.isEmpty)
    #expect(started.duration(to: .now) < .seconds(2))
}

@Test func antigravityIgnoresTruncatedLogBeforeUsage() {
    let noisy = "Warning: retry {incomplete log\n" + sampleUsage
    let result = AntigravityUsageParser.parse(stdout: Data(noisy.utf8))
    #expect(result.status == .connected)
    #expect(result.primaryWindow?.remainingPercent == 50)
    let unrelated = sampleUsage.replacingOccurrences(of: #""usage""#, with: #""other""#)
    #expect(AntigravityUsageParser.parse(stdout: Data(unrelated.utf8)).windows.isEmpty)
}

@Test func antigravityDisambiguatesSuffixCollisions() {
    let payload = #"""
    {"command":{"data":{"groups":[{"id":"group","buckets":[
        {"window":"5h","remaining_fraction":0.1},{"window":"five_hour","remaining_fraction":0.2},
        {"window":"5h#2","remaining_fraction":0.3}]}]}}}
    """#
    let result = AntigravityUsageParser.parse(stdout: Data(payload.utf8))
    #expect(result.windows.count == 3)
    #expect(Set(result.windows.map(\.id)).count == 3)
    #expect(result.planTitle?.contains("周") == false)
}

@Test func antigravityAllowsGracefulTerminationBeforeForceKill() async throws {
    // Keep an explicit exit so sh cannot exec the last sleep and lose its trap.
    let result = try await runShell(#"""
    trap 'printf stopped; exit 23' TERM
    printf ready
    /bin/sleep 5
    exit 0
    """#, timeout: 0.5)
    #expect(result.timedOut)
    #expect(result.exitCode == 23)
    #expect(result.stdout == Data("readystopped".utf8))
}

@Test func httpRejectsPrecancelledRequestsWithoutLoading() async throws {
    let url = try #require(URL(string: "https://quota.invalid/"))
    let http = QuotaHTTP { _ in
        Issue.record("已取消的任务不能启动 HTTP 请求")
        return (Data("{}".utf8), 200)
    }
    let task = Task { () -> QuotaHTTPError? in
        withUnsafeCurrentTask { $0?.cancel() }
        do throws(QuotaHTTPError) { _ = try await http.request(url, token: "fixture"); return nil }
        catch { return error }
    }
    #expect(await task.value == .cancelled)
}

@Test func providerAccountIdentifiersIsolateResetAndHistory() async throws {
    let (snapA, snapB): (ProviderSnapshot, ProviderSnapshot) = try await withTemporaryDirectory { dir in
        // ChatGPT uses tokens.account_id even when the API response omits email.
        let chatAuth = dir.appending(path: "auth.json")
        try Data(#"{"tokens":{"access_token":"tok","account_id":"acct-123"}}"#.utf8).write(to: chatAuth)
        let chatHTTP = QuotaHTTP { _ in
            (Data(#"{"plan_type":"plus","rate_limit":{"primary_window":{"used_percent":25,"limit_window_seconds":18000}}}"#.utf8), 200)
        }
        let chatSnapshot = await ChatGPTProvider(authURL: chatAuth, http: chatHTTP).fetchSnapshot()
        #expect(chatSnapshot.accountLabel == nil)
        #expect(chatSnapshot.accountID != nil)

        // Switching GeminiLocal between two accounts isolates both ResetDetector and QuotaHistoryStore.
        let credsA = dir.appending(path: "a.json")
        let credsB = dir.appending(path: "b.json")
        try Data(#"{"access_token":"token-a"}"#.utf8).write(to: credsA)
        try Data(#"{"access_token":"token-b"}"#.utf8).write(to: credsB)
        let httpA = QuotaHTTP { req in
            if req.url?.absoluteString.contains("loadCodeAssist") == true {
                return (Data(#"{"cloudaicompanionProject":"proj-a"}"#.utf8), 200)
            }
            return (Data(#"{"buckets":[{"modelId":"gemini-2.5-pro","remainingFraction":0.1}]}"#.utf8), 200)
        }
        let httpB = QuotaHTTP { req in
            if req.url?.absoluteString.contains("loadCodeAssist") == true {
                return (Data(#"{"cloudaicompanionProject":"proj-b"}"#.utf8), 200)
            }
            return (Data(#"{"buckets":[{"modelId":"gemini-2.5-pro","remainingFraction":1.0}]}"#.utf8), 200)
        }
        let a = await GeminiLocalProvider(credentialURLs: [credsA], antigravityURL: dir.appending(path: "none"),
                                          keychain: nil, http: httpA).fetchSnapshot()
        let b = await GeminiLocalProvider(credentialURLs: [credsB], antigravityURL: dir.appending(path: "none"),
                                          keychain: nil, http: httpB).fetchSnapshot()
        return (a, b)
    }
    #expect(snapA.accountID != nil && snapB.accountID != nil && snapA.accountID != snapB.accountID)
    await MainActor.run {
        let memory = InMemoryKeyValueStore()
        let detector = ResetDetector(defaults: memory, now: snapB.fetchedAt)
        #expect(detector.detect(in: snapA, now: snapB.fetchedAt).isEmpty)
        #expect(detector.detect(in: snapB, now: snapB.fetchedAt).isEmpty)

        let history = QuotaHistoryStore(defaults: memory, now: snapB.fetchedAt)
        history.record(snapshot: snapA, now: snapB.fetchedAt)
        history.record(snapshot: snapB, now: snapB.fetchedAt)
        #expect(history.usageSummary(for: .geminiLocal, accountID: snapB.accountID, now: snapB.fetchedAt).totalBurn24h == 0)
    }
}
