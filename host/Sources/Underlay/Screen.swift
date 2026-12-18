// One full-screen window per display, showing one scanout and taking the
// input meant for it.
import AppKit

final class ScreenView: NSView {
    let input: InputTranslator
    let capture: PointerCapture
    /// The guest's cursor, drawn where the guest puts it on a window that
    /// covers its screen. The guest's compositor reports no hot spot, so
    /// the Mac's cursor wearing the guest's image would sit off from where
    /// clicks land.
    let overlay = CursorOverlay()
    let covering: Bool
    /// The guest's screen.
    let tiles = Tiles()
    /// Frame rate and stutter, on request.
    let hud = StutterHUD()
    /// A cursor of transparent pixels. An image with a size and no pixels
    /// can come out as the arrow.
    private let blank: NSCursor = {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 16, pixelsHigh: 16, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = NSSize(width: 16, height: 16)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return NSCursor(image: image, hotSpot: .zero)
    }()

    init(frame: NSRect, input: InputTranslator, capture: PointerCapture, covering: Bool) {
        self.input = input
        self.capture = capture
        self.covering = covering
        super.init(frame: frame)
        wantsLayer = true
        layer = CALayer()
        layer!.backgroundColor = NSColor.black.cgColor
        layer!.isOpaque = true
        layer!.addSublayer(tiles.layer)
        layer!.addSublayer(overlay.layer)
        layer!.addSublayer(hud.layer)
        layerContentsRedrawPolicy = .never
        // The trackpad's touches, for the guest's touchpad. Resting ones
        // (a palm, a thumb waiting to click) macOS keeps to itself.
        allowedTouchTypes = [.indirect]
        wantsRestingTouches = false
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// The guest's cursor as the host's, in a window: it follows the mouse
    /// with no frame of delay. Hidden while the overlay draws the guest's
    /// or the guest has none.
    private var cursor: NSCursor?

    /// Sets the guest's cursor from its pixels, which are the scanout's.
    func setCursor(_ c: (image: CGImage, hot: CGPoint)?) {
        if let c {
            let scale = window?.backingScaleFactor ?? 2
            let size = NSSize(width: CGFloat(c.image.width) / scale, height: CGFloat(c.image.height) / scale)
            cursor = NSCursor(image: NSImage(cgImage: c.image, size: size),
                              hotSpot: NSPoint(x: c.hot.x / scale, y: c.hot.y / scale))
        } else {
            cursor = nil
        }
        refreshCursor()
    }

    /// Shows the cursor for who has the pointer now. Hiding the Mac's
    /// cursor is not enough on its own: macOS shows it again when the app
    /// leaves the front, so after a trip to macOS the count of hides can be
    /// short and the parked cursor would show.
    func refreshCursor() {
        window?.invalidateCursorRects(for: self)
        overlay.show(covering && guestHasPointer)
        // The parked cursor does not move, so no cursor update would come.
        if capture.on {
            blank.set()
        } else if let w = window, w.isKeyWindow, bounds.contains(convert(w.mouseLocationOutsideOfEventStream, from: nil)) {
            shownCursor.set()
        }
    }

    /// On a covering window the overlay draws the guest's cursor, and the
    /// Mac's is the blank one; parked while the guest has the pointer, it
    /// would otherwise show at the parking place.
    private var shownCursor: NSCursor { covering ? blank : cursor ?? blank }

    override func resetCursorRects() { addCursorRect(bounds, cursor: shownCursor) }

    override func cursorUpdate(with event: NSEvent) { shownCursor.set() }

    /// The guest's cursor shows while the guest holds the pointer or the
    /// pointer is on one of its screens; elsewhere macOS's cursor is the one.
    private var guestHasPointer: Bool { capture.on || ScreenView.under(NSEvent.mouseLocation) != nil }

    /// Coming from another app's window, the cursor is that app's, which
    /// `NSCursor.current` does not know.
    override func mouseEntered(with event: NSEvent) {
        ScreenView.refreshEvery()
        if !capture.on { shownCursor.set() }
    }

    /// A cursor set by the frontmost app stays until that app sets another:
    /// macOS asks no one while the pointer is over another app's window,
    /// the menu bar or the Dock, so the blank cursor would stay until a click.
    override func mouseExited(with event: NSEvent) {
        ScreenView.refreshEvery()
        giveCursorBackIfOutside()
    }

    private static func refreshEvery() {
        NSApp.windows.compactMap { $0 as? ScreenWindow }.forEach { $0.view.refreshCursor() }
    }

    private func giveCursorBackIfOutside() {
        guard !capture.on, ScreenView.under(NSEvent.mouseLocation) == nil else { return }
        // A window of the app in front sets that app's cursor itself, and
        // the arrow would come over it.
        if !NSApp.isActive, ScreenView.frontAppOwnsWindowUnderPointer() { return }
        NSCursor.arrow.set()
    }

    private static func frontAppOwnsWindowUnderPointer() -> Bool {
        guard let front = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let pointer = CGEvent(source: nil)?.location,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]] else { return false }
        let top = windows.first { window in
            guard (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds) else { return false }
            return rect.contains(pointer)
        }
        return top?[kCGWindowOwnerPID as String] as? pid_t == front
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect, .cursorUpdate], owner: self))
    }

    override func layout() {
        super.layout()
        tiles.relayout()
        overlay.relayout()
        hud.place(in: bounds, scale: window?.backingScaleFactor ?? 2)
    }

    private func move(_ e: NSEvent) {
        if capture.on {
            // macOS can drop a cursor set while the app was coming to the
            // front, and the parked cursor never moves to ask again.
            if NSCursor.current != blank { blank.set() }
            capture.moved(e, scale: Double(window?.backingScaleFactor ?? 2))
        } else {
            // A drag's events come to the window it began in, wherever the
            // mouse is. So do the key window's moves, but outside every
            // screen those are macOS's, its cursor included.
            let drag = e.type != .mouseMoved
            (ScreenView.under(NSEvent.mouseLocation) ?? (drag ? self : nil))?.follow(NSEvent.mouseLocation)
        }
    }

    /// The guest's screen at a point of the Mac's, if its display shows it.
    private static func under(_ point: NSPoint) -> ScreenView? {
        NSApp.windows.lazy.compactMap { $0 as? ScreenWindow }
            .first { $0.isVisible && $0.isOnActiveSpace && $0.frame.contains(point) }?.view
    }

    /// The guest's pointer to where the Mac's cursor is, wearing the guest's cursor.
    private func follow(_ point: NSPoint) {
        guard let window else { return }
        let local = convert(window.convertPoint(fromScreen: point), from: nil)
        input.move(to: local, in: bounds)
        // Past the screen's edge a drag goes on in the guest, its pointer
        // held at the edge, and macOS's cursor shows where the mouse is.
        let wanted = bounds.contains(local) ? shownCursor : NSCursor.arrow
        if NSCursor.current != wanted { wanted.set() }
    }

    private func button(_ e: NSEvent, down: Bool) {
        if capture.on { return capture.button(e, down: down) }
        if down { move(e) }
        // The guest presses every device's buttons where its one pointer is,
        // and the mouse has the buttons the absolute pointer lacks.
        if e.buttonNumber <= 2 {
            input.button(e, down: down)
        } else {
            capture.mouse.button(e, down: down)
        }
    }

    override func keyDown(with e: NSEvent) { input.key(e, down: true) }
    override func keyUp(with e: NSEvent) { input.key(e, down: false) }
    override func flagsChanged(with e: NSEvent) { input.flagsChanged(e) }
    override func mouseMoved(with e: NSEvent) { move(e) }
    override func mouseDragged(with e: NSEvent) { move(e) }
    override func rightMouseDragged(with e: NSEvent) { move(e) }
    override func otherMouseDragged(with e: NSEvent) { move(e) }
    override func mouseDown(with e: NSEvent) { button(e, down: true) }
    override func mouseUp(with e: NSEvent) { button(e, down: false) }
    override func rightMouseDown(with e: NSEvent) { button(e, down: true) }
    override func rightMouseUp(with e: NSEvent) { button(e, down: false) }
    override func otherMouseDown(with e: NSEvent) { button(e, down: true) }
    override func otherMouseUp(with e: NSEvent) { button(e, down: false) }
    override func scrollWheel(with e: NSEvent) {
        if capture.on { capture.scroll(e) } else if !capture.scrolledByContacts(e) { input.scroll(e) }
    }

    override func touchesBegan(with e: NSEvent) { if capture.on { capture.touches(e, in: self) } }
    override func touchesMoved(with e: NSEvent) { if capture.on { capture.touches(e, in: self) } }
    override func touchesEnded(with e: NSEvent) { if capture.on { capture.touches(e, in: self) } }
    override func touchesCancelled(with e: NSEvent) { if capture.on { capture.touches(e, in: self) } }
    override func pressureChange(with e: NSEvent) { if capture.on { capture.pressure(e) } }

    // Key equivalents (Cmd+…) belong to the guest, not to a menu.
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        input.key(e, down: true)
        return true
    }
}

final class ScreenWindow: NSWindow, NSWindowDelegate {
    /// Over the menu bar, which a covering window hides, and so over every
    /// panel and alert.
    static let coveringLevel = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)

    let view: ScreenView
    /// The display the window shows the scanout on. `screen` cannot say:
    /// it is nil while the app is hidden.
    let display: CGDirectDisplayID
    /// Whether the window covers the whole panel, the rows beside the notch
    /// included, on a desktop Space: macOS's full screen stops below the notch.
    let coversNotch: Bool

    static func coversNotch(_ screen: NSScreen, covering: Bool) -> Bool {
        covering && screen.safeAreaInsets.top > 0
    }

    /// Covering windows go full screen, each on a Space of its own, except
    /// the one of a panel with a notch.
    init(screen: NSScreen, input: InputTranslator, capture: PointerCapture, covering: Bool) {
        view = ScreenView(frame: NSRect(origin: .zero, size: screen.frame.size), input: input, capture: capture,
                          covering: covering)
        display = Screens.id(screen)
        coversNotch = Self.coversNotch(screen, covering: covering)
        let styleMask: NSWindow.StyleMask = coversNotch ? [.borderless] : covering
            ? [.titled, .resizable, .fullSizeContentView] : [.titled, .resizable, .closable, .miniaturizable]
        super.init(contentRect: screen.frame, styleMask: styleMask, backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        backgroundColor = .black
        contentView = view
        // Keys go to the first responder, which is the window itself until
        // a click makes it the view: the guest's keys must not wait for one.
        initialFirstResponder = view
        makeFirstResponder(view)
        delegate = self
        if coversNotch {
            level = Self.coveringLevel
            collectionBehavior = [.fullScreenNone, .ignoresCycle]
        } else if covering {
            titleVisibility = .hidden
            titlebarAppearsTransparent = true
            // Full screen only once on its own display (FullScreenQueue):
            // macOS takes a new window of an app in full screen into full
            // screen itself, on the display of the app's key window.
            collectionBehavior = [.fullScreenNone]
        }
    }

    /// Moves the window to its display's leftmost desktop Space, and then calls
    /// `placed`. The window is on no Space until a moment after it is ordered
    /// in, so this asks again until it is.
    func settleOnDesktop(triesLeft: Int = 40, placed: @escaping () -> Void = {}) {
        guard coversNotch, isVisible, triesLeft > 0 else { return }
        if Spaces.moveToFirstDesktop(self) { return placed() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.settleOnDesktop(triesLeft: triesLeft - 1, placed: placed)
        }
    }

    /// The settings and the alerts are windows of the app: while one is key
    /// the covering window leaves them its place.
    func yield(to key: NSWindow?) {
        if coversNotch || styleMask.contains(.fullScreen) {
            level = key is ScreenWindow ? Self.coveringLevel : .normal
        }
    }

    /// Told when a transition into full screen has ended, or failed.
    var fullScreenSettled: (ScreenWindow) -> Void = { _ in }

    func windowDidEnterFullScreen(_ notification: Notification) {
        yield(to: NSApp.keyWindow)
        fullScreenSettled(self)
    }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) { fullScreenSettled(self) }

    /// While the guest is in front nothing of macOS shows: no Dock and no
    /// menu bar. Mission Control still switches Spaces (the app's
    /// Ctrl-Opt-Cmd-Left and Ctrl-Opt-Cmd-Right ask it to), and the app's own
    /// chords are the way out.
    func window(_ window: NSWindow, willUseFullScreenPresentationOptions proposed: NSApplication.PresentationOptions)
        -> NSApplication.PresentationOptions {
        [.fullScreen, .hideDock, .hideMenuBar]
    }

    /// A window ordered front comes up on the active display, wherever
    /// it was put.
    func backToDisplay() {
        guard let screen = NSScreen.screens.first(where: { Screens.id($0) == display }) else { return }
        setFrame(screen.frame, display: false)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    // Borderless windows are otherwise kept below the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        coversNotch ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }
}

/// Takes windows into full screen one after another: macOS can drop a
/// transition that begins while another one runs.
final class FullScreenQueue {
    private var waiting: [ScreenWindow] = []
    private var entering: ScreenWindow?

    /// The windows that are on screen and not full screen yet.
    func enter(_ windows: [ScreenWindow]) {
        waiting += windows.filter { window in
            window.isVisible && !window.coversNotch && !window.styleMask.contains(.fullScreen) && window !== entering
                && !waiting.contains { $0 === window }
        }
        next()
    }

    /// The window's transition is over, or the window is gone.
    func forget(_ window: ScreenWindow) {
        waiting.removeAll { $0 === window }
        if entering === window { entering = nil }
        next()
    }

    private func next() {
        guard entering == nil, !waiting.isEmpty else { return }
        let window = waiting.removeFirst()
        entering = window
        window.backToDisplay()
        window.collectionBehavior = [.fullScreenPrimary]
        window.toggleFullScreen(nil)
    }
}
