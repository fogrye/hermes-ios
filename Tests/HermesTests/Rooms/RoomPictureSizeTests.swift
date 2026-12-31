import CoreGraphics
import Foundation
import HermesCore
import Testing
import UIKit
@testable import Hermes

/// A group chat takes files over the WebSocket only, and the server closes a socket that stays silent for a minute behind
/// one large frame: a picture goes smaller instead.
@MainActor
struct RoomPictureSizeTests {
    private func noise(side: Int) throws -> Data {
        var generator = SystemRandomNumberGenerator()
        let bytes = Data((0..<(side * side * 4)).map { _ in UInt8.random(in: 0...255, using: &generator) })
        let provider = try #require(CGDataProvider(data: bytes as CFData))
        let bitmap = CGImage(
            width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
        let image = try #require(bitmap)
        return try #require(UIImage(cgImage: image).jpegData(compressionQuality: 1))
    }

    @Test func aLargePictureReachesTheGroupSmaller() async throws {
        let service = FakeRoomService()
        let room = RoomEventFixture.room("r1")
        service.seed(room)
        let model = RoomViewModel(room: room, service: service, sleep: ManualSleeper().sleep, now: { testNow })
        let data = try noise(side: 1200)
        #expect(data.count > 1_000_000)
        let picture = PendingAttachment(kind: .image, data: data, filename: "IMG_1.jpg", mimeType: "image/jpeg")
        await model.attach(inOrder: [{ picture }]).value
        await model.open()
        await model.deliver(try #require(model.queueDraft()))

        let upload = try #require(service.read(\.uploads).first)
        #expect(upload.data.count <= 400_000)
        #expect(UIImage(data: upload.data) != nil && upload.mime == "image/jpeg")
    }
}
