// The Mac's displays as the guest's scanouts: 0 is the built-in panel, the
// rest the external displays, one scanout each. A scanout keeps its number
// while its display is away (lid closed, cable out) and is reported to the
// guest as disconnected.
import AppKit
import CoreGraphics

struct ScreenMode: Equatable {
    var width: Int
    var height: Int
    var hz: Int
    var widthMM: Int
    var heightMM: Int
    /// The base block of the monitor's EDID, whose identity the guest shows.
    var edid: Data?

    var arg: String { "\(width)x\(height)@\(hz)" }

    /// underlayd's `--display` argument for the screen.
    var displayArgument: String {
        arg + (widthMM > 0 && heightMM > 0 ? ",mm=\(widthMM)x\(heightMM)" : "")
            + (edid.map { ",edid=" + $0.map { String(format: "%02x", $0) }.joined() } ?? "")
    }
}

enum Screens {
    /// The built-in panel and the most displays an Apple silicon Mac drives.
    static let count = 5
    static let builtIn = 0
    static let firstExternal = 1
    /// What the built-in panel is assumed to be when it is not online at
    /// launch (lid closed): the 14-inch panel. Corrected when it appears.
    static let builtInFallback = ScreenMode(width: 3024, height: 1964, hz: 120, widthMM: 0, heightMM: 0, edid: Edid.builtInPanel)
    static let externalFallback = ScreenMode(width: 2560, height: 1440, hz: 120, widthMM: 0, heightMM: 0, edid: nil)

    static func id(_ screen: NSScreen) -> CGDirectDisplayID {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    /// The part of the screen Linux gets, in the Mac's arrangement (origin
    /// top left, the main display's): all of it, the rows beside the notch
    /// included.
    static func area(_ screen: NSScreen) -> CGRect { CGDisplayBounds(id(screen)) }

    /// The camera housing at the top of a MacBook's panel, in the scanout's
    /// pixels, origin top left: the gap between the two unobscured top
    /// corners, as deep as the safe area's top inset. Nil for a screen
    /// without one.
    static func notch(_ screen: NSScreen) -> (x: Int, width: Int, height: Int)? {
        let top = screen.safeAreaInsets.top
        guard top > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea else {
            return nil
        }
        // The left area starts at the screen's left edge, so its width is
        // where the notch starts, whatever coordinates the areas are in.
        let scale = screen.backingScaleFactor
        let width = screen.frame.width - left.width - right.width
        guard width > 0 else { return nil }
        return (Int((left.width * scale).rounded()), Int((width * scale).rounded()), Int((top * scale).rounded()))
    }

    /// The screen's mode, with the monitor's EDID if one of `edids` is its.
    static func mode(_ screen: NSScreen, edids: [Data]) -> ScreenMode {
        let scale = screen.backingScaleFactor
        let mm = CGDisplayScreenSize(id(screen))
        let size = area(screen).size
        return ScreenMode(width: Int(size.width * scale), height: Int(size.height * scale),
                          hz: max(screen.maximumFramesPerSecond, 60),
                          widthMM: Int(mm.width.rounded()), heightMM: Int(mm.height.rounded()),
                          edid: Edid.base(of: id(screen), among: edids))
    }

    /// Where the screen's area is in the Mac's arrangement, in the
    /// scanout's pixels.
    static func placement(_ screen: NSScreen, scanout: Int) -> Proto.Placement {
        let origin = area(screen).origin
        let scale = screen.backingScaleFactor
        return Proto.Placement(scanout: UInt32(scanout), x: Int32((origin.x * scale).rounded()),
                               y: Int32((origin.y * scale).rounded()))
    }

    fileprivate static func uuid(_ screen: NSScreen) -> String {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(id(screen))?.takeRetainedValue(),
              let string = CFUUIDCreateString(nil, uuid) else { return "\(id(screen))" }
        return string as String
    }

    /// Top to bottom, then left to right, by position in the arrangement.
    fileprivate static func arrangedBefore(_ a: NSScreen, _ b: NSScreen) -> Bool {
        let (a, b) = (CGDisplayBounds(id(a)).origin, CGDisplayBounds(id(b)).origin)
        return (a.y, a.x) < (b.y, b.x)
    }
}

/// The scanout of each of the Mac's displays. The built-in panel has the
/// first. An external display has one for the app's run, by its UUID: the
/// ones there are at launch take theirs in the order they are arranged, so
/// the guest's names follow the layout, and one that arrives later takes the
/// lowest that is free, or else the lowest whose display is away.
final class Slots {
    private var held: [Int: String] = [:]

    /// The screen on each scanout now, if any.
    func current() -> [Int: NSScreen] {
        var out: [Int: NSScreen] = [:]
        var arriving: [NSScreen] = []
        let online = Set(NSScreen.screens.map(Screens.uuid))
        for screen in NSScreen.screens {
            if CGDisplayIsBuiltin(Screens.id(screen)) != 0 {
                out[Screens.builtIn] = out[Screens.builtIn] ?? screen
            } else if let slot = held.first(where: { $0.value == Screens.uuid(screen) })?.key {
                out[slot] = screen
            } else {
                arriving.append(screen)
            }
        }
        for screen in arriving.sorted(by: Screens.arrangedBefore) {
            let externals = Screens.firstExternal..<Screens.count
            guard let slot = externals.first(where: { held[$0] == nil })
                    ?? externals.first(where: { !online.contains(held[$0]!) }) else {
                NSLog("Underlay: no scanout for %@", screen.localizedName)
                continue
            }
            held[slot] = Screens.uuid(screen)
            out[slot] = screen
        }
        return out
    }
}
