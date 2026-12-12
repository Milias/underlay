// Which Space each display shows and the order its Spaces come in, read
// from the window server's private calls since macOS has no public ones,
// and Mission Control's own Ctrl-Left and Ctrl-Right to move a display
// between them.
import AppKit

struct SpaceID: Hashable { let raw: Int }

enum Spaces {
    private typealias Connection = @convention(c) () -> Int32
    private typealias ManagedSpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias SpacesForWindows = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?

    private static let coreGraphics = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW)
    private static func symbol<T>(_ name: String, as _: T.Type) -> T? {
        dlsym(coreGraphics, name).map { unsafeBitCast($0, to: T.self) }
    }
    private static let connection = symbol("CGSMainConnectionID", as: Connection.self)?()
    private static let managedSpaces = symbol("CGSCopyManagedDisplaySpaces", as: ManagedSpaces.self)
    private static let spacesForWindows = symbol("CGSCopySpacesForWindows", as: SpacesForWindows.self)
    private static let allSpaces: Int32 = 7

    struct Display {
        let shown: SpaceID
        let order: [SpaceID]
    }

    private static func uuid(_ display: CGDirectDisplayID) -> String? {
        CGDisplayCreateUUIDFromDisplayID(display).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String }
    }

    static func display(_ id: CGDirectDisplayID) -> Display? {
        guard let connection, let managedSpaces, let uuid = uuid(id),
              let all = managedSpaces(connection)?.takeRetainedValue() as? [[String: Any]],
              let d = all.first(where: { ($0["Display Identifier"] as? String) == uuid }),
              let shown = (d["Current Space"] as? [String: Any])?["ManagedSpaceID"] as? Int,
              let spaces = d["Spaces"] as? [[String: Any]] else { return nil }
        return Display(shown: SpaceID(raw: shown),
                       order: spaces.compactMap { ($0["ManagedSpaceID"] as? Int).map(SpaceID.init) })
    }

    static func space(of window: NSWindow) -> SpaceID? {
        guard let connection, let spacesForWindows,
              let spaces = spacesForWindows(connection, allSpaces, [window.windowNumber] as CFArray)?
                  .takeRetainedValue() as? [Int] else { return nil }
        return spaces.first.map(SpaceID.init)
    }

    /// How many Spaces right, or left when negative, `display` is from the
    /// Space of `window`; nil when that Space is not one of the display's.
    static func steps(from display: CGDirectDisplayID, to window: NSWindow) -> Int? {
        guard let d = Spaces.display(display), let target = space(of: window),
              let from = d.order.firstIndex(of: d.shown), let to = d.order.firstIndex(of: target) else { return nil }
        return to - from
    }

    /// Mission Control's Ctrl-Right, or Ctrl-Left for negative `steps`, on
    /// the display the cursor is on when Mission Control reads them.
    static func move(_ steps: Int) {
        let arrow: CGKeyCode = steps > 0 ? 0x7C : 0x7B
        for _ in 0..<abs(steps) {
            for down in [true, false] {
                let key = CGEvent(keyboardEventSource: nil, virtualKey: arrow, keyDown: down)
                key?.flags = [.maskControl, .maskSecondaryFn, .maskNumericPad]
                key?.post(tap: .cghidEventTap)
            }
        }
    }
}

/// Takes displays, one after another, to the Space of their guest window.
/// Mission Control moves the display the cursor is on when it reads the
/// keys, so each display waits for the one before it to arrive. It drops
/// keys that come while a Space slides or while the chord that started the
/// trip is still held, so the trip waits for the chord's release and sends
/// a display that has not arrived its keys again.
final class SpaceTrip {
    private var waiting: [ScreenWindow]
    private var moving: ScreenWindow?
    private var tries = 0
    private let cursor = CGEvent(source: nil)?.location
    private var observer: NSObjectProtocol?
    private var timeout: Timer?

    private static let triesPerDisplay = 3
    private static let chord: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]

    init(windows: [ScreenWindow]) { waiting = windows }

    deinit { finish() }

    func start() {
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.arrived() }
        afterRelease()
    }

    private func afterRelease() {
        guard CGEventSource.flagsState(.hidSystemState).isDisjoint(with: Self.chord) else {
            timeout = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: false) { [weak self] _ in self?.afterRelease() }
            return
        }
        next()
    }

    /// The display still on its way, or the next one not on its window's
    /// Space yet, counted when its turn comes: the one before can have
    /// moved it.
    private func next() {
        timeout?.invalidate()
        if let moving, tries < Self.triesPerDisplay, let steps = Spaces.steps(from: moving.display, to: moving), steps != 0 {
            return send(steps)
        }
        moving = nil
        while !waiting.isEmpty {
            let window = waiting.removeFirst()
            guard let steps = Spaces.steps(from: window.display, to: window), steps != 0 else { continue }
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
        guard let moving, Spaces.steps(from: moving.display, to: moving) == 0 else { return }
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
