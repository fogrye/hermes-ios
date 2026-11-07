import CoreGraphics
import Testing
@testable import HermesMarkdownUI

@Suite("Edge fade of horizontal scrolls")
struct EdgeFadeTests {
    @Test("nothing fades when everything fits")
    func fits() {
        #expect(ScrollEdges.edges(offset: 0, content: 300, container: 300) == ScrollEdges())
        #expect(ScrollEdges.edges(offset: 0, content: 200, container: 300) == ScrollEdges())
    }

    @Test("at rest the trailing side fades")
    func atStart() {
        #expect(ScrollEdges.edges(offset: 0, content: 600, container: 300) == ScrollEdges(leading: false, trailing: true))
    }

    @Test("in the middle both sides fade")
    func middle() {
        #expect(ScrollEdges.edges(offset: 120, content: 600, container: 300) == ScrollEdges(leading: true, trailing: true))
    }

    @Test("at the end only the leading side fades")
    func atEnd() {
        #expect(ScrollEdges.edges(offset: 300, content: 600, container: 300) == ScrollEdges(leading: true, trailing: false))
    }

    @Test("rubber-banding and sub-point offsets do not flip the fade")
    func tolerance() {
        #expect(ScrollEdges.edges(offset: -20, content: 600, container: 300) == ScrollEdges(leading: false, trailing: true))
        #expect(ScrollEdges.edges(offset: 0.5, content: 600, container: 300) == ScrollEdges(leading: false, trailing: true))
        #expect(ScrollEdges.edges(offset: 320, content: 600, container: 300) == ScrollEdges(leading: true, trailing: false))
        #expect(ScrollEdges.edges(offset: 299.5, content: 600, container: 300) == ScrollEdges(leading: true, trailing: false))
    }
}
