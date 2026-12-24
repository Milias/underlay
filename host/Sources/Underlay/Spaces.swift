// Which Space each display shows and the order its Spaces come in, read
// from the window server's private calls since macOS has no public ones,
// and the trackpad swipe that moves a display between them, posted too fast
// for macOS to show the slide.
import AppKit

struct SpaceID: Hashable { let raw: Int }

enum Spaces {
    private typealias ManagedSpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias SpacesForWindows = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias MoveWindows = @convention(c) (Int32, CFArray, CFArray) -> Void

    private static let managedSpaces = WindowServer.symbol("CGSCopyManagedDisplaySpaces", as: ManagedSpaces.self)
    private static let spacesForWindows = WindowServer.symbol("CGSCopySpacesForWindows", as: SpacesForWindows.self)
    private static let addWindows = WindowServer.symbol("CGSAddWindowsToSpaces", as: MoveWindows.self)
    private static let removeWindows = WindowServer.symbol("CGSRemoveWindowsFromSpaces", as: MoveWindows.self)
    private static let allSpaces: Int32 = 7
    private static let desktopType = 0

    private enum SwipeField {
        static let eventType = CGEventField(rawValue: 55)!
        static let gesture = CGEventField(rawValue: 110)!
        static let axis = CGEventField(rawValue: 123)!
        static let progress = CGEventField(rawValue: 124)!
        static let horizontalVelocity = CGEventField(rawValue: 129)!
        static let verticalVelocity = CGEventField(rawValue: 130)!
        static let phase = CGEventField(rawValue: 132)!
    }

    private enum SwipePhase: Int64, CaseIterable { case began = 1, changed = 2, ended = 4 }

    private static let dockControlEvent: Int64 = 30
    private static let dockSwipeGesture: Int64 = 23
    private static let horizontalAxis: Int64 = 1
    private static let imperceptibleProgress = 0.000016
    private static let velocityWithoutSlide = 2000.0

    struct Display {
        let shown: SpaceID
        let order: [SpaceID]
        let desktops: [SpaceID]
    }

    private static func uuid(_ display: CGDirectDisplayID) -> String? {
        CGDisplayCreateUUIDFromDisplayID(display).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String }
    }

    static func display(_ id: CGDirectDisplayID) -> Display? {
        guard let connection = WindowServer.connection, let managedSpaces, let uuid = uuid(id),
              let all = managedSpaces(connection)?.takeRetainedValue() as? [[String: Any]],
              let d = all.first(where: { ($0["Display Identifier"] as? String) == uuid }),
              let shown = (d["Current Space"] as? [String: Any])?["ManagedSpaceID"] as? Int,
              let spaces = d["Spaces"] as? [[String: Any]] else { return nil }
        func managedID(_ space: [String: Any]) -> SpaceID? { (space["ManagedSpaceID"] as? Int).map(SpaceID.init) }
        return Display(shown: SpaceID(raw: shown), order: spaces.compactMap(managedID),
                       desktops: spaces.filter { $0["type"] as? Int == desktopType }.compactMap(managedID))
    }

    private static func spaces(of window: NSWindow) -> [SpaceID] {
        guard let connection = WindowServer.connection, let spacesForWindows,
              let spaces = spacesForWindows(connection, allSpaces, [window.windowNumber] as CFArray)?
                  .takeRetainedValue() as? [Int] else { return [] }
        return spaces.map(SpaceID.init)
    }

    static func space(of window: NSWindow) -> SpaceID? { spaces(of: window).first }

    /// Moves the window to the leftmost desktop Space of its display. A window on
    /// a desktop Space covers the whole panel, which full screen does not.
    /// False while the window is on no Space, as right after it is ordered in.
    static func moveToFirstDesktop(_ window: ScreenWindow) -> Bool {
        let previous = spaces(of: window)
        guard !previous.isEmpty, let connection = WindowServer.connection, let addWindows, let removeWindows,
              let display = display(window.display), let desktop = display.desktops.first else { return false }
        if display.desktops.count < 2 {
            NSLog("Underlay: display %u has one desktop; a second keeps macOS a desktop of its own", window.display)
        }
        let leaving = previous.filter { $0 != desktop }
        if !leaving.isEmpty {
            let numbers = [window.windowNumber] as CFArray
            addWindows(connection, numbers, [desktop.raw] as CFArray)
            removeWindows(connection, numbers, leaving.map(\.raw) as CFArray)
        }
        return true
    }

    /// How many Spaces right, or left when negative, `display` is from the
    /// Space `offset` Spaces right of the one of `window`; nil when that is
    /// not one of the display's.
    static func steps(from display: CGDirectDisplayID, to window: NSWindow, offset: Int = 0) -> Int? {
        guard let d = Spaces.display(display), let target = space(of: window),
              let from = d.order.firstIndex(of: d.shown), let to = d.order.firstIndex(of: target),
              d.order.indices.contains(to + offset) else { return nil }
        return to + offset - from
    }

    /// Moves the display the cursor is on `steps` Spaces right, or left when
    /// negative, unless its Spaces end before that.
    static func moveDisplayUnderCursor(_ steps: Int) {
        guard let cursor = CGEvent(source: nil)?.location else { return }
        var id = CGDirectDisplayID()
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(cursor, 1, &id, &count) == .success, count == 1, let d = display(id),
              let shown = d.order.firstIndex(of: d.shown), d.order.indices.contains(shown + steps) else { return }
        swipe(steps, at: cursor)
    }

    /// Moves `display` `steps` Spaces right, or left when negative. macOS
    /// moves the display the cursor is on, so the cursor is left there.
    static func move(_ display: CGDirectDisplayID, _ steps: Int) {
        let bounds = CGDisplayBounds(display)
        let middle = CGPoint(x: bounds.midX, y: bounds.midY)
        CGWarpMouseCursorPosition(middle)
        swipe(steps, at: middle)
    }

    private static func swipe(_ steps: Int, at point: CGPoint) {
        let velocity = velocityWithoutSlide * Double(steps)
        for _ in 0..<abs(steps) {
            for phase in SwipePhase.allCases {
                guard let event = CGEvent(source: nil) else { return }
                event.setIntegerValueField(SwipeField.eventType, value: dockControlEvent)
                event.setIntegerValueField(SwipeField.gesture, value: dockSwipeGesture)
                event.setIntegerValueField(SwipeField.axis, value: horizontalAxis)
                event.setIntegerValueField(SwipeField.phase, value: phase.rawValue)
                event.setDoubleValueField(SwipeField.progress, value: steps > 0 ? imperceptibleProgress : -imperceptibleProgress)
                event.setDoubleValueField(SwipeField.horizontalVelocity, value: velocity)
                event.setDoubleValueField(SwipeField.verticalVelocity, value: velocity)
                event.location = point
                event.flags = []
                event.post(tap: .cgSessionEventTap)
            }
        }
    }
}

/// Takes displays, all at once, to the Space of their guest window, or to
/// the one `offset` Spaces right of it. A display that has not arrived is
/// sent again.
final class SpaceTrip {
    private let windows: [ScreenWindow]
    private let offset: Int
    private var tries = 0
    private var observer: NSObjectProtocol?
    private var timeout: Timer?

    private static let maximumTries = 3
    private static let arrivalTimeout: TimeInterval = 1

    init(windows: [ScreenWindow], offset: Int = 0) {
        self.windows = windows
        self.offset = offset
    }

    deinit { finish() }

    var isRunning: Bool { observer != nil }

    func start() {
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.finishIfArrived() }
        send()
    }

    private func stepsLeft(_ window: ScreenWindow) -> Int {
        Spaces.steps(from: window.display, to: window, offset: offset) ?? 0
    }

    private func send() {
        let away = windows.filter { stepsLeft($0) != 0 }
        guard !away.isEmpty, tries < Self.maximumTries else { return finish() }
        tries += 1
        let cursor = CGEvent(source: nil)?.location
        for window in away {
            let steps = stepsLeft(window)
            NSLog("Underlay: display %u goes %d Spaces over, try %d", window.display, steps, tries)
            Spaces.move(window.display, steps)
        }
        if let cursor { CGWarpMouseCursorPosition(cursor) }
        timeout = Timer.scheduledTimer(withTimeInterval: Self.arrivalTimeout, repeats: false) { [weak self] _ in self?.send() }
    }

    private func finishIfArrived() {
        if windows.allSatisfy({ stepsLeft($0) == 0 }) { finish() }
    }

    private func finish() {
        timeout?.invalidate()
        guard let observer else { return }
        NSWorkspace.shared.notificationCenter.removeObserver(observer)
        self.observer = nil
    }
}
