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

@Suite("DashboardClient – projects and git")
struct ProjectsClientTests {
    @Test func theTreeIsOneReadForEveryAgent() async throws {
        let transport = FakeHTTPTransport { _ in
            .json(
                #"{"projects":[{"id":"__no_project__","label":"Home","isNoProject":true,"sessionCount":2,"sessionIds":["a","b"]}],"#
                    + #""active_id":null,"errors":[]}"#
            )
        }
        let tree = try await makeClient(transport: transport).projectTree(previewLimit: 3)
        let request = try #require(transport.requests.first)
        #expect(request.method == "GET")
        #expect(request.path == "/api/profiles/projects/tree")
        #expect(request.query == ["preview_limit": "3", "session_limit": "2000"])
        #expect(request.query["profile"] == nil, "no profile: every agent")
        #expect(tree.home?.sessionIDs == ["a", "b"])
    }

    @Test func worktreesAndBranchesAndStatusAskForOnePath() async throws {
        let transport = FakeHTTPTransport { request in
            switch request.path {
            case "/api/git/worktrees":
                .json(#"{"worktrees":[{"path":"/r","branch":"main","isMain":true,"detached":false,"locked":false}]}"#)
            case "/api/git/branches":
                .json(#"{"branches":[{"name":"main","checkedOut":true,"isDefault":true,"isRemote":false,"worktreePath":"/r"}]}"#)
            default: .json(#"{"branch":"main","changed":2,"untracked":1,"conflicted":0}"#)
            }
        }
        let client = makeClient(transport: transport)
        let trees = try await client.gitWorktrees(path: "/r")
        let branches = try await client.gitBranches(path: "/r")
        let status = try await client.gitStatus(path: "/r")
        #expect(trees.map(\.path) == ["/r"])
        #expect(branches.map(\.name) == ["main"])
        #expect(status.isDirty)
        #expect(transport.requests.map(\.query["path"]) == ["/r", "/r", "/r"])
    }

    @Test func aNewBranchWorktreeNamesTheDirectoryAndTheBranch() async throws {
        let transport = FakeHTTPTransport { _ in .json(#"{"path":"/r/.worktrees/fix","branch":"fix","repoRoot":"/r"}"#) }
        let added = try await makeClient(transport: transport).addWorktree(
            repoPath: "/r", request: .newBranch(name: "fix", base: "main")
        )
        let request = try #require(transport.requests.first)
        #expect(request.method == "POST")
        #expect(request.path == "/api/git/worktree/add")
        #expect(request.json == .object([
            "path": .string("/r"), "name": .string("fix"), "branch": .string("fix"), "base": .string("main"),
        ]))
        #expect(added == AddedWorktree(path: "/r/.worktrees/fix", branch: "fix", repoRoot: "/r"))
    }

    @Test func aNewBranchWithoutABaseSendsNone() async throws {
        let transport = FakeHTTPTransport { _ in .json(#"{"path":"/r/.worktrees/fix"}"#) }
        _ = try await makeClient(transport: transport).addWorktree(repoPath: "/r", request: .newBranch(name: "fix", base: nil))
        #expect(transport.requests.first?.json?["base"] == nil)
    }

    @Test func anExistingBranchIsCheckedOutIntoAWorktree() async throws {
        let transport = FakeHTTPTransport { _ in .json(#"{"path":"/r/.worktrees/login","branch":"login"}"#) }
        _ = try await makeClient(transport: transport).addWorktree(repoPath: "/r", request: .existingBranch("login"))
        #expect(transport.requests.first?.json == .object(["path": .string("/r"), "existingBranch": .string("login")]))
    }

    @Test func removingCarriesTheForceFlag() async throws {
        let transport = FakeHTTPTransport { _ in .json(#"{"removed":"/w"}"#) }
        let client = makeClient(transport: transport)
        try await client.removeWorktree(repoPath: "/r", worktreePath: "/w", force: false)
        try await client.removeWorktree(repoPath: "/r", worktreePath: "/w", force: true)
        #expect(transport.requests[0].path == "/api/git/worktree/remove")
        #expect(transport.requests[0].json == .object(["path": .string("/r"), "worktreePath": .string("/w"), "force": .bool(false)]))
        #expect(transport.requests[1].json?["force"] == .bool(true))
    }

    @Test func aDirtyCheckoutIsRefusedWithGitsOwnWords() async throws {
        let transport = FakeHTTPTransport { _ in
            .json(400, #"{"detail":"fatal: '/w' contains modified or untracked files, use --force to delete it"}"#)
        }
        let error = await #expect(throws: DashboardError.self) {
            try await makeClient(transport: transport).removeWorktree(repoPath: "/r", worktreePath: "/w", force: false)
        }
        #expect(ProjectFailure(try #require(error)) == .dirtyCheckout)
    }
}
