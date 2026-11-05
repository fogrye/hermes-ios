import Foundation
import HermesCore
import Testing

@testable import HermesNetworking

private let epoch = Date(timeIntervalSince1970: 1_800_000_000)

private func makeClient(transport: FakeHTTPTransport) -> DashboardClient {
    let credential = Credential.bearer(TokenSet(
        accessToken: "T", refreshToken: "RT", expiresAt: epoch.addingTimeInterval(3600), provider: "basic", userID: "tester"
    ))
    return DashboardClient(
        account: Account(server: testServer, credential: credential, displayName: "Tester"), store: nil, transport: transport,
        now: { epoch }, onSessionExpired: {}
    )
}

private let jobJSON = #"""
{"id":"j1","name":"Morning briefing","prompt":"Hi","schedule":{"kind":"cron","expr":"0 9 * * *","display":"0 9 * * *"},
"schedule_display":"0 9 * * *","enabled":true,"state":"scheduled","deliver":"local","model":null,"provider":null,
"next_run_at":"2026-11-06T09:00:00+01:00","profile":"scout"}
"""#

@Suite("DashboardClient – scheduled jobs")
struct CronClientTests {
    @Test func listsEveryAgentsJobs() async throws {
        let transport = FakeHTTPTransport { _ in .json("[\(jobJSON)]") }
        let jobs = try await makeClient(transport: transport).cronJobs()
        let request = try #require(transport.requests.first)
        #expect(request.method == "GET")
        #expect(request.path == "/api/cron/jobs")
        #expect(request.query == ["profile": "all"])
        #expect(jobs.map(\.id) == ["j1"])
        #expect(jobs[0].profile == "scout")
    }

    @Test func oneJobCarriesItsProfileHint() async throws {
        let transport = FakeHTTPTransport { _ in .json(jobJSON) }
        let client = makeClient(transport: transport)
        _ = try await client.cronJob(id: "j1", profile: "scout")
        _ = try await client.cronJob(id: "j1", profile: nil)
        #expect(transport.requests[0].path == "/api/cron/jobs/j1")
        #expect(transport.requests[0].query == ["profile": "scout"])
        #expect(transport.requests[1].query.isEmpty, "the default agent is the unscoped profile")
    }

    @Test func runsAreLimitedToOneToAHundred() async throws {
        let transport = FakeHTTPTransport { _ in
            .json(#"{"runs":[{"id":"cron_output:j1:x","source":"cron_output","title":"COMPLETED · hi"}],"limit":100}"#)
        }
        let client = makeClient(transport: transport)
        let runs = try await client.cronRuns(jobID: "j1", profile: nil, limit: 500)
        _ = try await client.cronRuns(jobID: "j1", profile: "scout", limit: 0)
        #expect(transport.requests[0].path == "/api/cron/jobs/j1/runs")
        #expect(transport.requests[0].query == ["limit": "100"])
        #expect(transport.requests[1].query == ["limit": "1", "profile": "scout"])
        #expect(runs.first?.status == .completed)
    }

    @Test func aProfileWithoutASessionStoreHasNoRuns() async throws {
        let transport = FakeHTTPTransport { _ in
            .json(503, #"{"detail":"Session store is not initialized. Start this profile's gateway to initialize it."}"#)
        }
        let runs = try await makeClient(transport: transport).cronRuns(jobID: "j1", profile: nil, limit: 20)
        #expect(runs.isEmpty)
    }

    @Test func createPostsTheBody() async throws {
        let transport = FakeHTTPTransport { _ in .json(jobJSON) }
        let body: [String: JSONValue] = ["prompt": .string("Hi"), "schedule": .string("0 9 * * *"), "deliver": .string("local")]
        let job = try await makeClient(transport: transport).createCronJob(body: body, profile: "scout")
        let request = try #require(transport.requests.first)
        #expect(request.method == "POST")
        #expect(request.path == "/api/cron/jobs")
        #expect(request.query == ["profile": "scout"])
        #expect(request.header("Content-Type") == "application/json")
        #expect(request.json == .object(body))
        #expect(job.id == "j1")
    }

    @Test func updatePutsTheUpdatesAndKeepsNullsThatClearAModel() async throws {
        let transport = FakeHTTPTransport { _ in .json(jobJSON) }
        let updates: [String: JSONValue] = ["name": .string("n"), "model": .null, "provider": .null]
        _ = try await makeClient(transport: transport).updateCronJob(id: "j1", updates: updates, profile: nil)
        let request = try #require(transport.requests.first)
        #expect(request.method == "PUT")
        #expect(request.path == "/api/cron/jobs/j1")
        #expect(request.json == .object(["updates": .object(updates)]))
        let sent = try #require(request.request.httpBody.flatMap { String(data: $0, encoding: .utf8) })
        #expect(sent.contains(#""model":null"#))
    }

    @Test func pauseResumeAndCancelArePosts() async throws {
        let transport = FakeHTTPTransport { request in
            request.path.hasSuffix("/cancel") ? .json(#"{"cancelled":true,"execution_id":"e1","job_id":"j1"}"#) : .json(jobJSON)
        }
        let client = makeClient(transport: transport)
        _ = try await client.pauseCronJob(id: "j1", profile: nil)
        _ = try await client.resumeCronJob(id: "j1", profile: nil)
        let result = try await client.cancelCronRun(id: "j1", profile: nil)
        #expect(transport.requests.map(\.method) == ["POST", "POST", "POST"])
        #expect(transport.requests.map(\.path) == ["/api/cron/jobs/j1/pause", "/api/cron/jobs/j1/resume", "/api/cron/jobs/j1/cancel"])
        #expect(result.cancelled)
        #expect(result.executionID == "e1")
    }

    @Test func triggerWaitsForTheRunForUpToADay() async throws {
        let transport = FakeHTTPTransport { _ in .json(jobJSON) }
        _ = try await makeClient(transport: transport).triggerCronJob(id: "j1", profile: nil)
        let request = try #require(transport.requests.first)
        #expect(request.path == "/api/cron/jobs/j1/trigger")
        #expect(request.request.timeoutInterval == 24 * 60 * 60)
    }

    @Test func aRunningJobAnswersConflict() async throws {
        let transport = FakeHTTPTransport { _ in
            .json(409, #"{"detail":"Job is already running or was claimed by another scheduler"}"#)
        }
        await #expect(throws: DashboardError.conflict("Job is already running or was claimed by another scheduler")) {
            _ = try await makeClient(transport: transport).triggerCronJob(id: "j1", profile: nil)
        }
    }

    @Test func aBadScheduleKeepsTheServersDetail() async throws {
        let transport = FakeHTTPTransport { _ in .json(400, #"{"detail":"Invalid schedule 'x'. Use:\n  - Interval: '30m'"}"#) }
        let error = await #expect(throws: DashboardError.self) {
            _ = try await makeClient(transport: transport).createCronJob(body: [:], profile: nil)
        }
        #expect(CronFailure.from(try #require(error)) == .schedule("Invalid schedule 'x'"))
    }

    @Test func deleteIsIdempotent() async throws {
        let transport = FakeHTTPTransport { request in
            request.path.hasSuffix("/gone") ? .json(404, #"{"detail":"Job not found"}"#) : .json(#"{"ok":true}"#)
        }
        let client = makeClient(transport: transport)
        try await client.deleteCronJob(id: "j1", profile: "scout")
        try await client.deleteCronJob(id: "gone", profile: nil)
        #expect(transport.requests[0].method == "DELETE")
        #expect(transport.requests[0].path == "/api/cron/jobs/j1")
        #expect(transport.requests[0].query == ["profile": "scout"])
    }

    @Test func deliveryTargetsAndBlueprintsUnwrapTheirEnvelopes() async throws {
        let transport = FakeHTTPTransport { request in
            if request.path.hasSuffix("delivery-targets") {
                return .json(#"{"targets":[{"id":"local","name":"Local (save only)","home_target_set":true,"home_env_var":null}]}"#)
            }
            return .json(#"{"blueprints":[{"key":"morning-brief","title":"Morning briefing","fields":[]}]}"#)
        }
        let client = makeClient(transport: transport)
        #expect(try await client.cronDeliveryTargets(profile: "scout").map(\.id) == ["local"])
        #expect(try await client.cronBlueprints(profile: nil).map(\.key) == ["morning-brief"])
        #expect(transport.requests[0].query == ["profile": "scout"])
    }

    @Test func instantiatingABlueprintScopesToTheProfileAndLeavesTheDefaultUnscoped() async throws {
        let transport = FakeHTTPTransport { _ in .json(jobJSON) }
        let client = makeClient(transport: transport)
        _ = try await client.instantiateCronBlueprint(key: "morning-brief", values: ["time": "08:00"], profile: nil)
        _ = try await client.instantiateCronBlueprint(key: "morning-brief", values: [:], profile: "scout")
        let request = try #require(transport.requests.first)
        #expect(request.method == "POST")
        #expect(request.path == "/api/cron/blueprints/instantiate")
        #expect(request.query.isEmpty)  // the server's `profile` defaults to "default"
        #expect(transport.requests[1].query == ["profile": "scout"])
        #expect(request.json == .object(["blueprint": .string("morning-brief"), "values": .object(["time": .string("08:00")])]))
    }

    @Test func chatListsAndSearchLeaveCronSessionsOut() async throws {
        let transport = FakeHTTPTransport { request in
            request.path.hasSuffix("search") ? .json(#"{"results":[]}"#) : .json(#"{"sessions":[],"total":0}"#)
        }
        let client = makeClient(transport: transport)
        _ = try await client.listSessions(profile: nil, limit: 40, offset: 0)
        _ = try await client.listSessions(profile: ProfileScope.all, limit: 40, offset: 0)
        _ = try await client.searchSessions(query: "x", profile: nil, limit: 10)
        #expect(transport.requests.count == 3)
        #expect(transport.requests.allSatisfy { $0.query["exclude_sources"] == "cron,cron_output" })
    }
}
