import CoreGraphics
import Testing
@testable import Underlay

private let screenBelow = CGVector(dx: 0, dy: 720)
private let screenAbove = CGVector(dx: 0, dy: -720)
private let screenRight = CGVector(dx: 1280, dy: 0)

private func hand(_ events: [CGVector], after warps: [CGVector]) -> [CGVector] {
    var unreported = UnreportedWarps()
    warps.forEach { unreported.add($0) }
    return events.map { unreported.removed(from: $0) }
}

@Test func warpReportedAfterEventsAlreadyOnTheirWay() {
    let events = [CGVector(dx: 9, dy: 38), CGVector(dx: 15, dy: 771), CGVector(dx: 16, dy: 47)]
    #expect(hand(events, after: [screenBelow])
        == [CGVector(dx: 9, dy: 38), CGVector(dx: 15, dy: 51), CGVector(dx: 16, dy: 47)])
}

@Test func warpsOfADiagonalCrossingReportedApartOrTogether() {
    let warps = [screenRight, screenBelow]
    #expect(hand([CGVector(dx: 1310, dy: 20), CGVector(dx: 30, dy: 740)], after: warps)
        == [CGVector(dx: 30, dy: 20), CGVector(dx: 30, dy: 20)])
    #expect(hand([CGVector(dx: 1310, dy: 740), CGVector(dx: 30, dy: 20)], after: warps)
        == [CGVector(dx: 30, dy: 20), CGVector(dx: 30, dy: 20)])
}

@Test func warpsThereAndBackReportedApart() {
    #expect(hand([CGVector(dx: 2, dy: 730), CGVector(dx: 2, dy: -730)], after: [screenBelow, screenAbove])
        == [CGVector(dx: 2, dy: 10), CGVector(dx: 2, dy: -10)])
}

@Test func warpNeverReportedDoesNotHideTheNext() {
    #expect(hand([CGVector(dx: 3, dy: -745)], after: [screenBelow, screenAbove]) == [CGVector(dx: 3, dy: -25)])
}
