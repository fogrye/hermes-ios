import HermesCore
import SwiftUI
import Testing
@testable import Hermes

/// Desktop's look vocabulary: stored shape strings, the shape and hue a name derives, `hsl()` colors, and which look an
/// agent row draws.
@MainActor
struct AvatarShapeTests {
    @Test func storedShapesParseTheWayDesktopWritesThem() {
        #expect(AvatarShape(wire: "hexagon", name: "x") == .hexagon)
        #expect(AvatarShape(wire: "Squircle", name: "x") == .squircle)
        #expect(AvatarShape(wire: "teardrop", name: "x") == .drop)
        #expect(AvatarShape(wire: "blobatar", name: "x") == .face(seed: "", kind: nil))
        #expect(AvatarShape(wire: "blobatar:abc12", name: "x") == .face(seed: "abc12", kind: nil))
        #expect(AvatarShape(wire: "blobatar:abc12:cloud", name: "x") == .face(seed: "abc12", kind: .cloud))
        #expect(AvatarShape(wire: "blobatar::sun", name: "x") == .face(seed: "", kind: .sun))
        #expect(AvatarShape(wire: "blobatar:abc12:nonsense", name: "x") == .face(seed: "abc12", kind: nil))
    }

    @Test func wireStringsRoundTrip() {
        let faces: [AvatarShape] = [.face(seed: "k9", kind: nil), .face(seed: "k9", kind: .organic), .face(seed: "", kind: .sun)]
        for shape in AvatarShape.pickerShapes + faces {
            #expect(AvatarShape(wire: shape.wire, name: "x") == shape)
        }
    }

    /// Values computed with Desktop's `defaultShapeFor` (`plugins/hermes-bots/avatar.tsx`) over the same names.
    @Test func aBotWithoutAShapeGetsTheShapeDesktopDerivesFromItsName() {
        #expect(AvatarShape(wire: nil, name: "scout") == .circle)
        #expect(AvatarShape(wire: nil, name: "scribe") == .drop)
        #expect(AvatarShape(wire: nil, name: "ledger") == .hexagon)
        #expect(AvatarShape(wire: nil, name: "wanderer") == .drop)
        #expect(AvatarShape(wire: "weird", name: "researcher") == .hexagon)
    }

    @Test func defaultHueMatchesDesktopsProfileColor() {
        // `hsl(318 68% 58%)` for "scout" in Desktop's `profileColor`.
        #expect(Color.profileColor(for: "scout") == Color.hsl(hue: 318, saturation: 0.68, lightness: 0.58))
        #expect(Color.profileColor(for: "wanderer") == Color.hsl(hue: 298, saturation: 0.68, lightness: 0.58))
    }

    @Test func colorsReadHexAndDesktopsHslStrings() throws {
        let hex = try #require(Color(css: "#0090FF"))
        #expect(hex == Color(hex: "#0090FF"))
        let spaced = try #require(Color(css: "hsl(120 68% 58%)"))
        let commas = try #require(Color(css: "hsl(120, 68%, 58%)"))
        #expect(spaced == commas)
        #expect(spaced == Color.hsl(hue: 120, saturation: 0.68, lightness: 0.58))
        #expect(Color(css: "teal") == nil)
        #expect(Color(css: "hsl(120)") == nil)
    }

    @Test func hslConversionMatchesKnownColors() throws {
        // hsl(0 100% 50%) is pure red, hsl(240 100% 50%) pure blue, hsl(0 0% 50%) mid grey.
        #expect(Color.hsl(hue: 0, saturation: 1, lightness: 0.5) == Color(red: 1, green: 0, blue: 0))
        #expect(Color.hsl(hue: 240, saturation: 1, lightness: 0.5) == Color(red: 0, green: 0, blue: 1))
        #expect(Color.hsl(hue: 0, saturation: 0, lightness: 0.5) == Color(red: 0.5, green: 0.5, blue: 0.5))
    }

    // MARK: Look of a bot

    @Test func lookReadsShapeColorAndEmojiFromTheMetadata() {
        let bot = BotProfile(
            name: "scout", meta: BotMeta(color: "hsl(210 68% 58%)", shape: "hexagon", custom: true, emoji: "🔎")
        )
        let look = AvatarLook(bot)
        #expect(look.shape == .hexagon)
        #expect(look.color == Color.hsl(hue: 210, saturation: 0.68, lightness: 0.58))
        #expect(look.emoji == "🔎")
        #expect(look.seed == "scout")
    }

    @Test func thePrimaryBotKeepsItsFixedVioletSquircleUntilCustomised() {
        let primary = AvatarLook(BotProfile(name: "default", isDefault: true))
        #expect(primary.shape == .squircle)
        #expect(primary.color != nil)

        let customised = AvatarLook(
            BotProfile(name: "default", isDefault: true, meta: BotMeta(color: "#E5484D", shape: "hexagon", custom: true))
        )
        #expect(customised.shape == .hexagon)
        #expect(customised.color == Color(hex: "#E5484D"))
    }

    @Test func aPhotoIsDrawnInARoundedSquareWhateverTheShapeAndWhileItLoads() {
        let loading = AvatarLook(BotProfile(name: "scout", hasAvatar: true, meta: BotMeta(imageKind: "photo", shape: "cloud")))
        #expect(loading.shape == .squircle)
        let dropped = AvatarLook(BotProfile(name: "scout", hasAvatar: true, meta: BotMeta(imageKind: "shape", shape: "cloud")))
        #expect(dropped.shape == .cloud, "a removed photo leaves the stored shape")
        #expect(loading.hasPhoto)
        #expect(!dropped.hasPhoto)
        #expect(!AvatarLook(BotProfile(name: "scout", meta: BotMeta(shape: "cloud"))).hasPhoto)
    }

    @Test func metadataDecodesTheNewFieldsAndToleratesOddOnes() throws {
        let json = #"""
        {"color":"hsl(30 68% 58%)","shape":"blobatar:q1:sun","custom":true,"sectionId":"sec-a","sectionName":"Team",
         "groups":["g1","g2"],"created":1700000000000,"emoji":"🦊","pinned":"true"}
        """#
        let meta = try JSONDecoder().decode(BotMeta.self, from: Data(json.utf8))
        #expect(meta.shape == "blobatar:q1:sun")
        #expect(meta.custom)
        #expect(meta.sectionID == "sec-a" && meta.sectionName == "Team")
        #expect(meta.groups == ["g1", "g2"])
        #expect(meta.created == 1_700_000_000_000)
        #expect(meta.emoji == "🦊")
        #expect(meta.pinned)

        let nulls = try JSONDecoder().decode(BotMeta.self, from: Data(#"{"sectionId":null,"sectionName":null,"shape":""}"#.utf8))
        #expect(nulls.sectionID == nil && nulls.sectionName == nil && nulls.shape == nil)
    }

    @Test func aNewBotCountsFromItsCreationUntilAnotherOneIsUsed() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let created = BotProfile(name: "new", meta: BotMeta(created: now.timeIntervalSince1970 * 1000))
        let used = BotProfile(name: "old", lastSession: BotSessionRef(id: "s", lastActive: now.addingTimeInterval(-3_600)))
        #expect(created.activity == now)
        #expect(BotSections.sorted([used, created]).map(\.name) == ["new", "old"])
        let usedLater = BotProfile(name: "old", lastSession: BotSessionRef(id: "s", lastActive: now.addingTimeInterval(60)))
        #expect(BotSections.sorted([created, usedLater]).map(\.name) == ["old", "new"])
    }
}
