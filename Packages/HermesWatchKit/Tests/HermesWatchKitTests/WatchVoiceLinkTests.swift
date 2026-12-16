import Foundation
import Testing

@testable import HermesWatchKit

struct WatchVoiceLinkTests {
    @Test func complicationLinkRoundTripsTheProfile() {
        let url = WatchVoiceLink.url(profile: "ops team")
        #expect(url.scheme == "hermes" && url.host == "voice")
        #expect(WatchVoiceLink.profile(in: url) == .some("ops team"))
    }

    @Test func linkWithoutAProfileMeansTheAgentForNewChats() {
        #expect(WatchVoiceLink.profile(in: WatchVoiceLink.url(profile: nil)) == .some(nil))
        #expect(WatchVoiceLink.profile(in: URL(string: "hermes://voice?profile=")!) == .some(nil))
    }

    @Test func otherLinksAreNotVoiceLinks() {
        #expect(WatchVoiceLink.profile(in: URL(string: "hermes://chat?session=1")!) == nil)
        #expect(WatchVoiceLink.profile(in: URL(string: "https://voice?profile=a")!) == nil)
    }
}
