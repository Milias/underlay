// One full-screen window per display, showing one scanout and taking the
// input meant for it.
import AppKit

final class ScreenView: NSView {
    let input: InputTranslator
    let capture: PointerCapture
    /// Whether the window covers its display. The overlay then draws the
    /// guest's cursor where the guest puts it, since the guest's compositor
    /// reports no hot spot, and the Mac's cursor is a blank one: wearing the
    /// guest's image it would sit off from where clicks land.
    var covering: Bool
    /// A hidden view may have no window.screen. Remember the panel's
    /// requested rate across ordering out, reattachment and sleep.
    private(set) var preferredRate: CAFrameRateRange = .default
    var onRateChange: (() -> Void)?

    func setRefreshRate(_ hz: Int) {
        guard hz > 0, Float(hz) != preferredRate.preferred else { return }
        let fps = Float(hz)
        preferredRate = CAFrameRateRange(minimum: fps, maximum: fps, preferred: fps)
        onRateChange?()
    }

    /// The guest's cursor, drawn while the guest holds the pointer or the
    /// pointer is on one of its screens.
    let overlay = CursorOverlay()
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

    /// Motion while the guest has the pointer, as the event gives it.
    var onCapturedMotion: ((CGFloat, CGFloat, Bool) -> Void)?
    /// The Mac's pointer came onto the view, at this point of it.
    var onEntered: ((NSPoint) -> Void)?

    /// The Mac's pointer left the view.
    var onExited: (() -> Void)?

    // Told also while another app is active (the tracking area below):
    // with a display of macOS's beside this one, the pointer coming over
    // is what makes the app active. Coming from another app's window, the
    // cursor is that app's, which `NSCursor.current` does not know.
    override func mouseEntered(with e: NSEvent) {
        ScreenView.refreshEvery()
        if !capture.on { shownCursor.set() }
        onEntered?(convert(e.locationInWindow, from: nil))
    }

    /// A cursor set by the frontmost app stays until that app sets another:
    /// macOS asks no one while the pointer is over another app's window,
    /// the menu bar or the Dock, so the blank cursor would stay until a click.
    override func mouseExited(with event: NSEvent) {
        ScreenView.refreshEvery()
        giveCursorBackIfOutside()
        onExited?()
    }

    private static func refreshEvery() {
        NSApp.windows.compactMap { $0 as? ScreenWindow }.forEach { $0.view.refreshCursor() }
    }

    private func giveCursorBackIfOutside() {
        guard covering, !capture.on, ScreenView.under(NSEvent.mouseLocation) == nil else { return }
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

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// The guest's cursor as the host's, while macOS has the pointer: it
    /// follows the mouse with no frame of delay. Hidden while the guest
    /// draws its own or has none.
    private(set) var cursor: NSCursor?
    private var cursorShape: (image: CGImage, hot: CGPoint)?
    private var cursorScale: CGFloat = 0

    /// Sets the guest's cursor from its pixels, which are the scanout's.
    func setCursor(_ c: (image: CGImage, hot: CGPoint)?) {
        cursorShape = c
        cursorScale = 0
        if c == nil {
            cursor = nil
            refreshCursor()
        } else {
            fitCursor()
        }
    }

    private func fitCursor() {
        guard let c = cursorShape else { return }
        let scale = tiles.pointsPerPixel(in: bounds) ?? 1 / (window?.backingScaleFactor ?? 2)
        guard scale != cursorScale else { return }
        cursorScale = scale
        let size = NSSize(width: CGFloat(c.image.width) * scale, height: CGFloat(c.image.height) * scale)
        cursor = NSCursor(image: NSImage(cgImage: c.image, size: size),
                          hotSpot: NSPoint(x: c.hot.x * scale, y: c.hot.y * scale))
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

    /// While the guest has the pointer the Mac's cursor waits, parked, and
    /// the overlay draws the guest's: a cursor set then would show at the
    /// parking place, so it is the blank one.
    private var shownCursor: NSCursor { covering || capture.on ? blank : cursor ?? blank }

    /// The guest's cursor shows while the guest holds the pointer or the
    /// pointer is on one of its screens; elsewhere macOS's cursor is the one.
    private var guestHasPointer: Bool { capture.on || ScreenView.under(NSEvent.mouseLocation) != nil }

    override func resetCursorRects() { addCursorRect(bounds, cursor: shownCursor) }

    override func cursorUpdate(with event: NSEvent) { shownCursor.set() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect, .cursorUpdate], owner: self))
    }

    override func layout() {
        super.layout()
        tiles.relayout()
        overlay.relayout()
        fitCursor()
        hud.place(in: bounds, scale: window?.backingScaleFactor ?? 2)
    }

    private func move(_ e: NSEvent) {
        if capture.on {
            guard capture.firstHearing(e) else { return }
            // macOS can drop a cursor set while the app was coming to the
            // front, and the parked cursor never moves to ask again.
            if NSCursor.current != blank { blank.set() }
            let motion = capture.moved(e)
            onCapturedMotion?(motion.dx, motion.dy, capture.dragging(e.type, buttons: NSEvent.pressedMouseButtons))
        } else if covering {
            // A drag's events come to the window it began in, wherever the
            // mouse is. So do the key window's moves, but outside every
            // screen those are macOS's, its cursor included.
            let drag = e.type != .mouseMoved
            (ScreenView.under(NSEvent.mouseLocation) ?? (drag ? self : nil))?.follow(NSEvent.mouseLocation)
        } else {
            input.move(to: convert(e.locationInWindow, from: nil), in: tiles.rect(in: bounds))
        }
    }

    /// The guest's screen at a point of the Mac's, if its display shows it.
    private static func under(_ point: NSPoint) -> ScreenView? {
        NSApp.windows.lazy.compactMap { $0 as? ScreenWindow }
            .first { $0.isVisible && $0.isOnActiveSpace && $0.frame.contains(point) }?.view
    }

    /// The guest's pointer to where the Mac's cursor is.
    private func follow(_ point: NSPoint) {
        guard let window else { return }
        let local = convert(window.convertPoint(fromScreen: point), from: nil)
        input.move(to: local, in: tiles.rect(in: bounds))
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
            if let code = Evdev.button(e.buttonNumber) { capture.mouse.button(code, down: down) }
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

extension ScreenWindow {
    /// AppKit can assign key status before the window reaches this Space.
    var presentedOnCurrentDesktop: Bool {
        isVisible && isOnActiveSpace && occlusionState.contains(.visible)
    }
}

final class ScreenWindow: NSWindow, NSWindowDelegate {
    /// Over the menu bar, which a covering window hides, and so over every
    /// panel and alert.
    static let coveringLevel = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)

    /// How the window shows its scanout. A full-screen window has a Space of
    /// its own, which macOS keeps below the notch; on a panel with a notch the
    /// window is a borderless one on a desktop Space, which covers the notch.
    enum Presentation {
        case windowed, fullScreen, notch

        init(screen: NSScreen, covering: Bool) {
            self = !covering ? .windowed : screen.safeAreaInsets.top > 0 ? .notch : .fullScreen
        }
    }

    let view: ScreenView
    /// The display the window shows the scanout on. `screen` cannot say:
    /// it is nil while the app is hidden.
    private(set) var display: CGDirectDisplayID
    private(set) var presentation: Presentation
    private var bar: WindowBar?
    private var windowedPlacement: (frame: NSRect, display: String)?
    private var afterFullScreenExit: (() -> Void)?
    private static let titledStyle: NSWindow.StyleMask = [.titled, .resizable, .closable, .miniaturizable]

    var isWindowed: Bool { presentation == .windowed }

    /// Keep the view and its live scanout, cursor, input translator and HUD.
    /// The covering frame must never become the saved window position.
    func setCovering(_ covering: Bool, on screen: NSScreen, machine: Machine?,
                     action: @escaping (GuestAction) -> Void) {
        guard isWindowed == covering else { return }
        view.input.releaseAll()
        if isMiniaturized { deminiaturize(nil) }
        if covering {
            windowedPlacement = (frame, Screens.key(self.screen ?? screen))
            if !frameAutosaveName.isEmpty {
                saveFrame(usingName: frameAutosaveName)
                setFrameAutosaveName("")
            }
            toolbar = nil
            bar = nil
            configure(Presentation(screen: screen, covering: true))
            cover(screen)
            finishPresentationChange()
        } else if styleMask.contains(.fullScreen) {
            afterFullScreenExit = { [weak self] in
                self?.showWindowed(on: screen, machine: machine, action: action)
                self?.makeKeyAndOrderFront(nil)
            }
        } else {
            showWindowed(on: screen, machine: machine, action: action)
        }
    }

    private func showWindowed(on screen: NSScreen, machine: Machine?, action: @escaping (GuestAction) -> Void) {
        configure(.windowed)
        installBar(on: screen, machine: machine, action: action)
        finishPresentationChange()
    }

    private func finishPresentationChange() {
        makeFirstResponder(view)
        view.covering = !isWindowed
        view.refreshCursor()
    }

    private func configure(_ presentation: Presentation) {
        self.presentation = presentation
        switch presentation {
        case .windowed:
            level = .normal
            collectionBehavior = [.fullScreenNone]
            styleMask = Self.titledStyle
            titleVisibility = .visible
            titlebarAppearsTransparent = false
            hasShadow = true
        case .fullScreen:
            level = .normal
            collectionBehavior = [.fullScreenNone]
            styleMask = [.titled, .resizable, .fullSizeContentView]
            titleVisibility = .hidden
            titlebarAppearsTransparent = true
            hasShadow = true
        case .notch:
            level = Self.coveringLevel
            collectionBehavior = [.fullScreenNone, .ignoresCycle]
            styleMask = .borderless
            hasShadow = false
        }
    }

    func installBar(on screen: NSScreen, machine: Machine?, action: @escaping (WindowBar.Action) -> Void) {
        guard isWindowed else { return }
        let desktop = machine?.desktop.flatMap(Desktop.init(name:))
        let detail = desktop.flatMap { $0 == .none ? nil : $0.title }
        let logo = machine.flatMap { DistroMark.logo($0.distro ?? "linux") }
        bar = WindowBar(window: self, name: machine?.name ?? "Linux", desktop: detail,
                        logo: logo, managed: machine != nil, action: action)
        // Each scanout remembers its window independently of fullscreen.
        cover(screen)
        let key = machine.map { "Guest-\($0.id)-\(Screens.key(screen))" }
        defer { if let key { setFrameAutosaveName(key) } }
        let initial = frame
        let chrome = frame.height - contentRect(forFrameRect: frame).height
        let saved: NSRect
        let destination: NSScreen
        if let placement = windowedPlacement {
            saved = placement.frame
            destination = NSScreen.screens.first { Screens.key($0) == placement.display } ?? screen
        } else if let key, setFrameUsingName(key, force: true) {
            saved = frame
            destination = self.screen ?? screen
        } else {
            return
        }
        let restored = WindowPlacement.guest(saved, in: destination.visibleFrame, aspect: screen.frame.size, chrome: chrome)
        setFrame(restored ?? initial, display: true)
    }

    func windowDidResize(_ notification: Notification) {
        bar?.resize(to: frame.width)
    }

    // Switching to a sheet or another scanout can take the key window
    // away without the app itself resigning active.
    func windowDidResignKey(_ notification: Notification) {
        view.input.releaseAll()
    }

    // User close keeps the scanout alive. Programmatic close() during
    // display removal bypasses this delegate method.
    var onUserClose: (() -> Void)?

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let onUserClose else { return true }
        onUserClose()
        return false
    }

    func windowWillClose(_ notification: Notification) {
        view.input.releaseAll()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard let bar, bar.managed else { return }
        let name = Machines.current.name
        if title != name {
            title = name
            bar.rename(name)
        }
    }

    init(screen: NSScreen, input: InputTranslator, capture: PointerCapture, covering: Bool) {
        let presentation = Presentation(screen: screen, covering: covering)
        view = ScreenView(frame: NSRect(origin: .zero, size: screen.frame.size), input: input, capture: capture,
                          covering: covering)
        display = Screens.id(screen)
        self.presentation = presentation
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        backgroundColor = .black
        contentView = view
        // Keys go to the first responder, which is the window itself until
        // a click makes it the view: the guest's keys must not wait for one.
        initialFirstResponder = view
        delegate = self
        configure(presentation)
        makeFirstResponder(view)
        cover(screen)
    }

    func windowDidChangeScreen(_ notification: Notification) {
        // A resizable guest can move between screens without a hotplug.
        // Covering windows follow the explicit assignment in cover().
        if isWindowed, let screen {
            view.setRefreshRate(screen.maximumFramesPerSecond)
        }
    }

    func cover(_ screen: NSScreen) {
        display = Screens.id(screen)
        view.setRefreshRate(screen.maximumFramesPerSecond)
        switch presentation {
        case .notch:
            setFrame(screen.frame, display: true)
            settleOnDesktop()
            return
        case .fullScreen:
            if !styleMask.contains(.fullScreen) { setFrame(screen.frame, display: true) }
            return
        case .windowed:
            break
        }
        let aspect = screen.frame.size
        guard aspect.width > 0, aspect.height > 0 else { return }
        contentAspectRatio = aspect
        let visible = screen.visibleFrame
        let avail = contentRect(forFrameRect: visible).size
        guard avail.width > 0, avail.height > 0 else { return }
        let k = min(avail.width / aspect.width, avail.height / aspect.height)
        let content = NSSize(width: floor(aspect.width * k), height: floor(aspect.height * k))
        let size = frameRect(forContentRect: NSRect(origin: .zero, size: content)).size
        let origin = NSPoint(x: visible.minX + floor((visible.width - size.width) / 2),
                             y: visible.minY + floor((visible.height - size.height) / 2))
        setFrame(NSRect(origin: origin, size: size), display: true)
    }

    /// Moves a window that covers the notch to its display's leftmost desktop
    /// Space, and then calls `placed`. The window is on no Space until a
    /// moment after it is ordered in, so this asks again until it is.
    func settleOnDesktop(triesLeft: Int = 40, placed: @escaping () -> Void = {}) {
        guard presentation == .notch, isVisible, triesLeft > 0 else { return }
        if Spaces.moveToFirstDesktop(self) { return placed() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.settleOnDesktop(triesLeft: triesLeft - 1, placed: placed)
        }
    }

    /// The settings and the alerts are windows of the app: while one is key
    /// the covering window leaves them its place.
    func yield(to key: NSWindow?) {
        if presentation == .notch || styleMask.contains(.fullScreen) {
            level = key is ScreenWindow ? Self.coveringLevel : .normal
        }
    }

    /// Told when a transition into or out of full screen has ended, or failed.
    var fullScreenSettled: (ScreenWindow) -> Void = { _ in }

    func windowDidEnterFullScreen(_ notification: Notification) {
        yield(to: NSApp.keyWindow)
        fullScreenSettled(self)
    }

    func windowDidFailToEnterFullScreen(_ window: NSWindow) { fullScreenSettled(self) }

    func windowDidExitFullScreen(_ notification: Notification) {
        level = .normal
        afterFullScreenExit?()
        afterFullScreenExit = nil
        fullScreenSettled(self)
    }

    func windowDidFailToExitFullScreen(_ window: NSWindow) { fullScreenSettled(self) }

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
        presentation == .notch ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }
}

/// Takes windows into and out of full screen one after another: macOS can
/// drop a transition that begins while another one runs.
final class FullScreenQueue {
    private var waiting: [ScreenWindow] = []
    private var changing: ScreenWindow?

    var isBusy: Bool { changing != nil }

    /// The windows that are on screen and not full screen yet.
    func enter(_ windows: [ScreenWindow]) {
        queue(windows.filter { $0.isVisible && $0.presentation == .fullScreen && !$0.styleMask.contains(.fullScreen) })
    }

    /// The windows that are full screen.
    func leave(_ windows: [ScreenWindow]) {
        queue(windows.filter { $0.styleMask.contains(.fullScreen) })
    }

    /// The window's transition is over, or the window is gone.
    func forget(_ window: ScreenWindow) {
        waiting.removeAll { $0 === window }
        if changing === window { changing = nil }
        next()
    }

    private func queue(_ windows: [ScreenWindow]) {
        waiting += windows.filter { window in window !== changing && !waiting.contains { $0 === window } }
        next()
    }

    private func next() {
        guard changing == nil, !waiting.isEmpty else { return }
        let window = waiting.removeFirst()
        changing = window
        if !window.styleMask.contains(.fullScreen) {
            window.backToDisplay()
            // macOS takes a new window of an app in full screen into full
            // screen itself, on the display of the app's key window: only a
            // window put back on its own display may go.
            window.collectionBehavior = [.fullScreenPrimary]
        }
        window.toggleFullScreen(nil)
    }
}

extension NSAlert {
    /// Runs the alert over the windows covering the screens, which would
    /// otherwise hide it and take its clicks.
    func runModalOverScreens() -> NSApplication.ModalResponse {
        window.level = NSWindow.Level(rawValue: ScreenWindow.coveringLevel.rawValue + 1)
        return runModal()
    }
}
