import SwiftUI
import Testing
@testable import Hermes

/// The pure parts of the fade that replaces "…": how long it is, where it sits on a cut-off line and which run of the line
/// is the ellipsis `Text` added (the drawing itself is checked on a simulator).
struct FadeTruncationTests {
    // MARK: Length

    @Test func theFadeIsAboutALineAndAHalfLong() {
        #expect(FadeTruncation.length(forLineHeight: 20) == 30)
    }

    @Test func theFadeStaysBetweenItsLimitsAtAnyTextSize() {
        #expect(FadeTruncation.length(forLineHeight: 4) == FadeTruncation.lengthRange.lowerBound)
        #expect(FadeTruncation.length(forLineHeight: 200) == FadeTruncation.lengthRange.upperBound)
    }

    @Test func theFadeGrowsWithTheLineHeightBetweenTheLimits() {
        #expect(FadeTruncation.length(forLineHeight: 18) < FadeTruncation.length(forLineHeight: 24))
    }

    // MARK: Where it sits

    @Test func aLeftToRightLineFadesAtItsRightEnd() throws {
        // Text covers 0…356 and the ellipsis stood at 356…369.
        let span = try #require(FadeTruncation.span(textMinX: 0, textMaxX: 356, ellipsisMidX: 362, length: 30))
        #expect(span == FadeTruncation.Span(opaqueX: 326, clearX: 356))
    }

    @Test func aRightToLeftLineFadesAtItsLeftEnd() throws {
        // Text covers 13…369 and the ellipsis stood at 0…13.
        let span = try #require(FadeTruncation.span(textMinX: 13, textMaxX: 369, ellipsisMidX: 6, length: 30))
        #expect(span == FadeTruncation.Span(opaqueX: 43, clearX: 13))
        #expect(span.opaqueX > span.clearX)
    }

    @Test func aFadeNeverLongerThanTheTextItFades() throws {
        let span = try #require(FadeTruncation.span(textMinX: 0, textMaxX: 12, ellipsisMidX: 20, length: 30))
        #expect(span.length == 12)
    }

    @Test func aLineWithNoVisibleTextHasNothingToFade() {
        #expect(FadeTruncation.span(textMinX: 5, textMaxX: 5, ellipsisMidX: 8, length: 30) == nil)
        #expect(FadeTruncation.span(textMinX: 0, textMaxX: 100, ellipsisMidX: 110, length: 0) == nil)
    }

    // MARK: A line that sticks out of its frame

    @Test func aTextWiderThanItsFrameFadesAtTheRightEdgeItSticksOutOf() throws {
        let span = try #require(FadeTruncation.overflowSpan(
            textMinX: 0, textMaxX: 190, lineMinX: 0, lineMaxX: 8, tolerance: 14, length: 30
        ))
        // The fade never gets longer than the frame it fades in.
        #expect(span == FadeTruncation.Span(opaqueX: 0, clearX: 8))
    }

    @Test func aTextThatSticksOutOnTheLeftFadesAtTheLeftEdge() throws {
        let span = try #require(FadeTruncation.overflowSpan(
            textMinX: -150, textMaxX: 100, lineMinX: 0, lineMaxX: 100, tolerance: 14, length: 30
        ))
        #expect(span == FadeTruncation.Span(opaqueX: 30, clearX: 0))
    }

    @Test func aTextThatSticksOutOnBothSidesFadesWhereItSticksOutMore() throws {
        let span = try #require(FadeTruncation.overflowSpan(
            textMinX: -20, textMaxX: 160, lineMinX: 0, lineMaxX: 100, tolerance: 14, length: 30
        ))
        #expect(span == FadeTruncation.Span(opaqueX: 70, clearX: 100))
    }

    @Test func aTrailingSpaceDoesNotCountAsOverflow() {
        // A wrapped line's trailing space is laid out past the end of the line.
        let tolerance = FadeTruncation.overflowTolerance(forLineHeight: 20)
        #expect(FadeTruncation.overflowSpan(
            textMinX: 0, textMaxX: 343 + 4.4, lineMinX: 0, lineMaxX: 343, tolerance: tolerance, length: 30
        ) == nil)
        #expect(FadeTruncation.overflowSpan(
            textMinX: -4.4, textMaxX: 343, lineMinX: 0, lineMaxX: 343, tolerance: tolerance, length: 30
        ) == nil)
    }

    @Test func aFrameWithNoWidthHasNothingToFade() {
        #expect(FadeTruncation.overflowSpan(
            textMinX: 0, textMaxX: 50, lineMinX: 0, lineMaxX: 0, tolerance: 14, length: 30
        ) == nil)
    }

    // MARK: Which run is the ellipsis

    @Test func theEllipsisIsTheRunWithTheGreatestCharacterIndex() {
        // Left to right: the ellipsis is the last run.
        #expect(FadeTruncation.positionOfGreatest(in: [0, 45, 46] as [Int?]) == 2)
        // Right to left: the visual first run holds the end of the text, the line reads from its right.
        #expect(FadeTruncation.positionOfGreatest(in: [53, 47, 5, 1] as [Int?]) == 0)
    }

    @Test func runsWithoutCharactersAreNotTheEllipsis() {
        #expect(FadeTruncation.positionOfGreatest(in: [nil, 3, nil] as [Int?]) == 1)
        #expect(FadeTruncation.positionOfGreatest(in: [Int?]()) == nil)
        #expect(FadeTruncation.positionOfGreatest(in: [nil, nil] as [Int?]) == nil)
    }

    // MARK: Curve

    @Test func theFadeKeepsAllAtTheOpaqueEndAndNothingAtTheClearEnd() {
        #expect(FadeTruncation.keep(at: 0) == 1)
        #expect(FadeTruncation.keep(at: 1) == 0)
        #expect(FadeTruncation.keep(at: -3) == 1)
        #expect(FadeTruncation.keep(at: 4) == 0)
    }

    @Test func theFadeKeepsHalfInTheMiddleAndOnlyEverFalls() {
        #expect(FadeTruncation.keep(at: 0.5) == 0.5)
        let samples = stride(from: 0.0, through: 1.0, by: 0.1).map { FadeTruncation.keep(at: $0) }
        #expect(zip(samples, samples.dropFirst()).allSatisfy { $0 >= $1 })
    }

    @Test func theEraserStopsRiseFromNothingToEverything() {
        let stops = FadeTruncation.eraseStops(steps: 4)
        #expect(stops.count == 5)
        #expect(stops.first?.location == 0)
        #expect(stops.last?.location == 1)
        #expect(stops.map(\.location) == stops.map(\.location).sorted())
    }
}

// MARK: Middle truncation

extension FadeTruncationTests {
    @Test func theEllipsisOfAMiddleCutIsTheRunBeforeTheJumpInTheIndices() {
        // "screenshot-2026" kept (0…11), the ellipsis at 12, the end continues at 40.
        #expect(FadeTruncation.positionOfMiddleEllipsis(in: [(0, 11), (12, 12), (40, 52)]) == 1)
    }

    @Test func aLineCutAtItsEndHasNoMiddleEllipsis() {
        #expect(FadeTruncation.positionOfMiddleEllipsis(in: [(0, 11), (12, 12)]) == nil)
        #expect(FadeTruncation.positionOfMiddleEllipsis(in: [(0, 5), (6, 11)]) == nil)
    }

    @Test func theMiddleEllipsisIsFoundWhateverTheOrderOfTheRuns() {
        #expect(FadeTruncation.positionOfMiddleEllipsis(in: [(40, 52), (12, 12), nil, (0, 11)]) == 1)
    }

    @Test func bothSidesOfTheGapFadeTowardsIt() throws {
        let spans = try #require(FadeTruncation.gapSpans(
            leftMinX: 0, leftMaxX: 102, rightMinX: 115, rightMaxX: 216, length: 30
        ))
        #expect(spans.left == FadeTruncation.Span(opaqueX: 72, clearX: 102))
        #expect(spans.right == FadeTruncation.Span(opaqueX: 145, clearX: 115))
    }

    @Test func aFadeNeverLongerThanItsSideOfTheGap() throws {
        let spans = try #require(FadeTruncation.gapSpans(
            leftMinX: 0, leftMaxX: 10, rightMinX: 20, rightMaxX: 25, length: 30
        ))
        #expect(spans.left.length == 10)
        #expect(spans.right.length == 5)
    }

    @Test func aGapWithNoTextOnOneSideHasNoFades() {
        #expect(FadeTruncation.gapSpans(leftMinX: 4, leftMaxX: 4, rightMinX: 20, rightMaxX: 90, length: 30) == nil)
        #expect(FadeTruncation.gapSpans(leftMinX: 0, leftMaxX: 40, rightMinX: 50, rightMaxX: 90, length: 0) == nil)
    }
}
