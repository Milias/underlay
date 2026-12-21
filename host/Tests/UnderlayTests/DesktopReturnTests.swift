import Testing
@testable import Underlay

@Test func failedDesktopReturnRetriesOnceThenReleases() {
    var restore = DesktopReturn()
    let id = restore.begin()
    #expect(restore.check(id, step: 0, eligible: true, visible: false) == .retry)
    #expect(restore.check(id, step: 1, eligible: true, visible: false) == .release)
    #expect(restore.check(id, step: 2, eligible: true, visible: false) == .finish)
}

@Test func newOrCancelledReturnInvalidatesQueuedRecovery() {
    var restore = DesktopReturn()
    let a = restore.begin()
    let b = restore.begin()
    #expect(restore.check(a, step: 1, eligible: true, visible: false) == .finish)
    #expect(restore.check(b, step: 0, eligible: true, visible: false) == .retry)
    restore.cancel()
    #expect(restore.check(b, step: 1, eligible: true, visible: false) == .finish)
    for (eligible, visible) in [(true, true), (false, false)] {
        let c = restore.begin()
        #expect(restore.check(c, step: 0, eligible: eligible, visible: visible) == .finish)
        #expect(restore.check(c, step: 1, eligible: true, visible: false) == .finish)
    }
}

@Test func desktopHistoryBoundsInputAndVisibilityEvents() {
    var history = DesktopHistory()
    for i in 0..<50 {
        history.record(.space, windowed: false, paused: true, visible: 0, total: 2,
                       active: true, captured: false, now: Double(i))
    }
    #expect(history.lines.count == 48)
    #expect(history.lines.first == "+2000ms  space  0/2 visible  full paused active free")
    #expect(history.lines.last?.hasPrefix("+49000ms") == true)
}

import UserNotifications

@Test func onlyOpeningCurrentBootNotificationReturnsToLinux() {
    let open = UNNotificationDefaultActionIdentifier
    #expect(Notices.opensLinux(action: open, session: "a", current: "a"))
    #expect(!Notices.opensLinux(action: open, session: "a", current: "b"))
    #expect(!Notices.opensLinux(action: open, session: nil, current: nil))
    #expect(!Notices.opensLinux(action: UNNotificationDismissActionIdentifier, session: "a", current: "a"))
}
