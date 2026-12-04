import Foundation
import Testing
@testable import TokenBarCore

private func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "TokenBar-tests-\(UUID())")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private let auth = #"{"tokens":{"access_token":"fixture-access","account_id":"fixture-account"}}"#

private func chat(_ json: String, status: Int = 200, authenticated: Bool = true) async throws -> ProviderSnapshot {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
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
    #expect(snapshot.windows[2].label.contains("24 小时窗口"))
    #expect(snapshot.primaryWindow?.id == "secondary")
    #expect(snapshot.headlineRemainingPercent == 43)
    #expect(snapshot.creditBalance == "12.5")
}

@Test(arguments: [401, 403])
func chatAuthFailures(status: Int) async throws {
    let snapshot = try await chat(auth, status: status)
    #expect(snapshot.status == .needsAuth)
    #expect(snapshot.statusMessage?.contains("fixture") == false)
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
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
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
    #expect(snapshot.windows.first?.resetAt != nil)
    #expect(snapshot.modelStatuses.count == 3)
    #expect(snapshot.modelStatuses.last?.available == false)
    #expect(snapshot.modelStatuses.last?.availableAt != nil)
    _ = await provider.fetchSnapshot()
    #expect(await requests.paths == ["v1internal:loadCodeAssist", "v1internal:retrieveUserQuota", "v1internal:retrieveUserQuota"])
}

@Test func localMissingCredentials() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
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

@Test func localQuotaWithoutProject() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appending(path: "creds")
    try Data(#"{"access_token":"fixture"}"#.utf8).write(to: path)
    let provider = GeminiLocalProvider(credentialURLs: [path], antigravityURL: directory, keychain: nil, http: QuotaHTTP { request in
        #expect(String(data: request.httpBody ?? Data(), encoding: .utf8) == "{}")
        if request.url?.lastPathComponent == "v1internal:loadCodeAssist" { return (Data(), 503) }
        return (Data(#"{"buckets":[{"modelId":"gemini-flash","remainingFraction":1}]}"#.utf8), 200)
    })
    #expect(await provider.fetchSnapshot().headlineRemainingPercent == 100)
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
    #expect(snapshot.windows[0].label == "Gemini · 5 小时")
    #expect(snapshot.windows[0].windowDurationSeconds == 18_000)
    #expect(snapshot.windows[0].resetAt != nil)
    #expect(abs(snapshot.windows[0].remainingPercent - 73) < 0.01)
    #expect(snapshot.windows[1].windowDurationSeconds == 604_800)
    // Untouched 1970-01-01 epoch sentinel should become nil resetAt with clean fallback label
    #expect(snapshot.windows[2].resetAt == nil)
    #expect(snapshot.windows[2].resetTextFallback == "未使用 · 满额")
    #expect(abs((snapshot.headlineRemainingPercent ?? 0) - 73) < 0.01)
    #expect(snapshot.modelStatuses.map(\.modelName) == ["Gemini 4 Neon", "Gemini 4 Carbon", "Claude Opus 5.5", "Claude Sonnet 5.5"])
    #expect(snapshot.modelStatuses.allSatisfy { $0.available })
}

@Test func antigravityProviderMissingBinaryAndAuthError() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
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
            #expect(exe.path == fakeBinary.path)
            #expect(args == ["-p", "/usage", "--output-format", "json", "--print-timeout", "30s"])
            #expect(env["AGY_CLI_DISABLE_AUTO_UPDATE"] == "true")
            return AntigravityCLIOutput(exitCode: 1, stdout: Data(), stderr: Data("Error: please sign in first".utf8))
        }
    )
    let authSnapshot = await authFailProvider.fetchSnapshot()
    #expect(authSnapshot.status == .needsAuth)
    #expect(authSnapshot.statusMessage?.contains("登录") == true)
}
