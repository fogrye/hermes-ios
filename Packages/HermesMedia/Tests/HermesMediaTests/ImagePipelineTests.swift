import CoreGraphics
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import HermesMedia

@Suite("Image pipeline")
struct ImagePipelineTests {
    @Test func largeOpaqueImageBecomesJPEGWithLongEdge2048AndAspectKept() throws {
        let png = try #require(TestImages.encode(TestImages.twoTone(width: 4000, height: 3000), as: .png))
        let result = try ImagePipeline.process(png)
        let info = try #require(TestImages.inspect(result.data))
        #expect(info.type == UTType.jpeg.identifier)
        #expect(result.mimeType == "image/jpeg")
        #expect(result.fileExtension == "jpg")
        #expect(info.width == 2048)
        #expect(info.height == 1536)
    }

    @Test func imageBelowLimitIsNotUpscaled() throws {
        let png = try #require(TestImages.encode(TestImages.twoTone(width: 300, height: 200), as: .png))
        let info = try #require(TestImages.inspect(try ImagePipeline.process(png).data))
        #expect(info.width == 300)
        #expect(info.height == 200)
    }

    @Test func tallImageLimitsHeight() throws {
        let png = try #require(TestImages.encode(TestImages.twoTone(width: 1000, height: 4000), as: .png))
        let info = try #require(TestImages.inspect(try ImagePipeline.process(png).data))
        #expect(info.height == 2048)
        #expect(info.width == 512)
    }

    @Test func smallPNGWithAlphaStaysPNG() throws {
        let png = try #require(TestImages.encode(TestImages.twoTone(width: 64, height: 64, opaque: false), as: .png))
        let result = try ImagePipeline.process(png)
        let info = try #require(TestImages.inspect(result.data))
        #expect(info.type == UTType.png.identifier)
        #expect(info.hasAlpha)
        #expect(result.mimeType == "image/png")
        #expect(result.fileExtension == "png")
    }

    @Test func largePNGWithAlphaBecomesJPEG() throws {
        let png = try #require(TestImages.encode(TestImages.noise(side: 1200), as: .png))
        #expect(png.count > ImagePipeline.maxPNGBytes)
        let result = try ImagePipeline.process(png)
        let info = try #require(TestImages.inspect(result.data))
        #expect(info.type == UTType.jpeg.identifier)
        #expect(result.mimeType == "image/jpeg")
    }

    @Test func transparentPixelsFlattenOntoWhiteWhenEncodedAsJPEG() throws {
        let png = try #require(TestImages.encode(TestImages.noise(side: 1200, transparentLeftHalf: true), as: .png))
        #expect(png.count > ImagePipeline.maxPNGBytes)
        let result = try ImagePipeline.process(png)
        #expect(TestImages.inspect(result.data)?.hasAlpha == false)
        let transparent = try #require(TestImages.pixel(result.data, x: 100, y: 600))
        #expect(transparent.r > 240 && transparent.g > 240 && transparent.b > 240)
    }

    @Test func exifOrientationIsApplied() throws {
        // 400×200 landscape tagged "rotate 90° clockwise" (6) displays as 200×400 portrait; red half ends up on top.
        let jpeg = try #require(TestImages.encode(TestImages.twoTone(width: 400, height: 200), as: .jpeg, orientation: 6))
        #expect(TestImages.inspect(jpeg)?.orientation == 6)
        let result = try ImagePipeline.process(jpeg)
        #expect(result.pixelSize == CGSize(width: 200, height: 400))
        let info = try #require(TestImages.inspect(result.data))
        #expect(info.width == 200)
        #expect(info.height == 400)
        let top = try #require(TestImages.pixel(result.data, x: 100, y: 50))
        let bottom = try #require(TestImages.pixel(result.data, x: 100, y: 350))
        #expect(top.r > 200 && top.b < 60)
        #expect(bottom.b > 200 && bottom.r < 60)
    }

    @Test func thumbnailIsJPEGNoLargerThan160() throws {
        let png = try #require(TestImages.encode(TestImages.twoTone(width: 3000, height: 1500), as: .png))
        let thumbnail = try #require(try ImagePipeline.process(png).thumbnail)
        let info = try #require(TestImages.inspect(thumbnail))
        #expect(info.type == UTType.jpeg.identifier)
        #expect(info.width == 160)
        #expect(info.height == 80)
    }

    @Test func thumbnailOfSmallImageIsNotUpscaled() throws {
        let png = try #require(TestImages.encode(TestImages.twoTone(width: 100, height: 50), as: .png))
        let thumbnail = try #require(try ImagePipeline.process(png).thumbnail)
        let info = try #require(TestImages.inspect(thumbnail))
        #expect(max(info.width, info.height) <= 160)
    }

    @Test func decodedImageEntryResizesAndEncodesOnce() throws {
        let result = try ImagePipeline.process(TestImages.twoTone(width: 3000, height: 2000))
        let info = try #require(TestImages.inspect(result.data))
        #expect(info.type == UTType.jpeg.identifier)
        #expect(info.width == 2048)
        #expect(info.height == 1365)
        let thumbnailData = try #require(result.thumbnail)
        let thumbnail = try #require(TestImages.inspect(thumbnailData))
        #expect(max(thumbnail.width, thumbnail.height) == 160)
    }

    @Test func decodedSmallOpaqueImageIsNotResized() throws {
        let result = try ImagePipeline.process(TestImages.twoTone(width: 300, height: 200))
        #expect(result.pixelSize == CGSize(width: 300, height: 200))
        #expect(result.mimeType == "image/jpeg")
    }

    @Test func heicInputBecomesJPEG() throws {
        guard let heic = TestImages.encode(TestImages.twoTone(width: 800, height: 600), as: .heic) else {
            Issue.record("HEIC encoding is unavailable on this host")
            return
        }
        #expect(TestImages.inspect(heic)?.type == UTType.heic.identifier)
        let result = try ImagePipeline.process(heic)
        #expect(TestImages.inspect(result.data)?.type == UTType.jpeg.identifier)
        #expect(result.mimeType == "image/jpeg")
    }

    @Test func garbageIsUnreadable() {
        #expect(throws: AttachmentError.unreadable) { try ImagePipeline.process(Data("not an image".utf8)) }
        #expect(throws: AttachmentError.unreadable) { try ImagePipeline.process(Data()) }
    }

    @Test(arguments: [
        ("IMG_0001.HEIC", "jpg", "IMG_0001.jpg"),
        ("holiday.photo.png", "jpg", "holiday.photo.jpg"),
        ("screenshot.jpg", "png", "screenshot.png"),
        ("noextension", "jpg", "noextension.jpg"),
        ("", "jpg", "image.jpg"),
    ])
    func filenameExtensionFollowsOutput(original: String, ext: String, expected: String) {
        #expect(ImagePipeline.filename(original, extension: ext) == expected)
    }
}
