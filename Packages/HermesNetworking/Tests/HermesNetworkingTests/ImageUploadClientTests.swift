import Foundation
import HermesCore
import Testing
@testable import HermesNetworking

private func makeClient(_ transport: FakeHTTPTransport) -> DashboardClient {
    DashboardClient(
        account: Account(server: testServer, credential: .sessionToken("tok"), displayName: "Tester"), store: nil,
        transport: transport, onSessionExpired: {}
    )
}

@Suite struct ImageUploadClientTests {
    @Test func aPictureGoesAsAJSONBodyToTheProfilesUploadFolder() async throws {
        let transport = FakeHTTPTransport { _ in .json(#"{"ok":true,"path":"/h/cache/images/x.jpg","mime_type":"image/jpeg"}"#) }
        let image = try await makeClient(transport)
            .uploadImage(Data([0xFF, 0xD8]), mimeType: "image/jpeg", filename: "a.jpg", profile: "scout") { _ in }
        #expect(image == HostImage(path: "/h/cache/images/x.jpg", mime: "image/jpeg"))
        let request = try #require(transport.requests.first)
        #expect(request.method == "POST" && request.path == "/api/chat/image-upload")
        #expect(request.query == ["profile": "scout"])
        #expect(request.json == .object(["data_url": .string("data:image/jpeg;base64,/9g="), "filename": .string("a.jpg")]))
    }

    @Test(arguments: [404, 405])
    func aServerWithoutTheRouteIsNotAnError(status: Int) async throws {
        let transport = FakeHTTPTransport { _ in .json(status, #"{"detail":"Not Found"}"#) }
        let image = try await makeClient(transport)
            .uploadImage(Data([1]), mimeType: "image/png", filename: "a.png", profile: nil) { _ in }
        #expect(image == nil)
    }

    @Test func aRefusedPictureThrows() async throws {
        let transport = FakeHTTPTransport { _ in .json(413, #"{"detail":"Image too large"}"#) }
        await #expect(throws: (any Error).self) {
            _ = try await makeClient(transport).uploadImage(Data([1]), mimeType: "image/png", filename: "a.png", profile: nil) { _ in }
        }
    }
}
