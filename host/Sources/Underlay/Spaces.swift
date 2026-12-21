// Which Space each display shows and the order its Spaces come in, read
// from the window server's private calls since macOS has no public ones,
// and Mission Control's own Ctrl-Left and Ctrl-Right to move a display
// between them.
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
    private static let postedEventMarker: Int64 = 0x5350_4143
    private static let heldChord: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]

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

    /// Whether `event` is one of the Ctrl-arrows `move` posts, which the key
    /// tap leaves to macOS.
    static func isPosted(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.eventSourceUserData) == postedEventMarker
    }

    /// Runs `act` once Ctrl, Opt and Cmd are all released, since Mission
    /// Control drops keys that arrive while the chord that asked for them is
    /// held. The returned timer cancels the wait.
    @discardableResult
    static func afterRelease(_ act: @escaping () -> Void) -> Timer {
        Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { timer in
            guard CGEventSource.flagsState(.hidSystemState).isDisjoint(with: heldChord) else { return }
            timer.invalidate()
            act()
        }
    }

    /// Mission Control's Ctrl-Right, or Ctrl-Left for negative `steps`, on
    /// the display the cursor is on when Mission Control reads them.
    static func move(_ steps: Int) {
        let arrow: CGKeyCode = steps > 0 ? 0x7C : 0x7B
        for _ in 0..<abs(steps) {
            for down in [true, false] {
                let key = CGEvent(keyboardEventSource: nil, virtualKey: arrow, keyDown: down)
                key?.flags = [.maskControl, .maskSecondaryFn, .maskNumericPad]
                key?.setIntegerValueField(.eventSourceUserData, value: postedEventMarker)
                key?.post(tap: .cghidEventTap)
            }
        }
    }
}

/// Takes displays, one after another, to the Space of their guest window,
/// or to the one `offset` Spaces right of it.
/// Mission Control moves the display the cursor is on when it reads the
/// keys, so each display waits for the one before it to arrive. It drops
/// keys that come while a Space slides or while the chord that started the
/// trip is still held, so the trip waits for the chord's release and sends
/// a display that has not arrived its keys again.
final class SpaceTrip {
    private var waiting: [ScreenWindow]
    private var moving: ScreenWindow?
    private var tries = 0
    private let offset: Int
    private let cursor = CGEvent(source: nil)?.location
    private var observer: NSObjectProtocol?
    private var timeout: Timer?

    private static let triesPerDisplay = 3

    init(windows: [ScreenWindow], offset: Int = 0) {
        waiting = windows
        self.offset = offset
    }

    deinit { finish() }

    var isRunning: Bool { observer != nil }

    func start() {
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.arrived() }
        timeout = Spaces.afterRelease { [weak self] in self?.next() }
    }

    /// The display still on its way, or the next one not on its window's
    /// Space yet, counted when its turn comes: the one before can have
    /// moved it.
    private func next() {
        timeout?.invalidate()
        if let moving, tries < Self.triesPerDisplay, let steps = Spaces.steps(from: moving.display, to: moving, offset: offset), steps != 0 {
            return send(steps)
        }
        moving = nil
        while !waiting.isEmpty {
            let window = waiting.removeFirst()
            guard let steps = Spaces.steps(from: window.display, to: window, offset: offset), steps != 0 else { continue }
            moving = window
            tries = 0
            return send(steps)
        }
        finish()
    }

    private func send(_ steps: Int) {
        guard let moving else { return }
        tries += 1
        NSLog("Underlay: display %u goes %d Spaces over, try %d", moving.display, steps, tries)
        let bounds = CGDisplayBounds(moving.display)
        CGWarpMouseCursorPosition(CGPoint(x: bounds.midX, y: bounds.midY))
        Spaces.move(steps)
        timeout = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self] _ in self?.next() }
    }

    private func arrived() {
        guard let moving, Spaces.steps(from: moving.display, to: moving, offset: offset) == 0 else { return }
        next()
    }

    private func finish() {
        timeout?.invalidate()
        guard let observer else { return }
        NSWorkspace.shared.notificationCenter.removeObserver(observer)
        self.observer = nil
        if let cursor { CGWarpMouseCursorPosition(cursor) }
    }
}
