// The window server's private calls, for what macOS has no public call for.
import AppKit

enum WindowServer {
    private typealias Connection = @convention(c) () -> Int32
    private typealias LockScreen = @convention(c) () -> Int32
    private typealias SetConnectionProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32

    private static let coreGraphics = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW)

    static func symbol<T>(_ name: String, as _: T.Type) -> T? {
        dlsym(coreGraphics, name).map { unsafeBitCast($0, to: T.self) }
    }

    static let connection = symbol("CGSMainConnectionID", as: Connection.self)?()

    /// Locks the Mac, as macOS's Ctrl-Cmd-Q does.
    static func lockScreen() {
        guard let login = dlopen("/System/Library/PrivateFrameworks/login.framework/login", RTLD_NOW),
              let lock = dlsym(login, "SACLockScreenImmediate") else {
            return NSLog("Underlay: the lock screen call is missing")
        }
        _ = unsafeBitCast(lock, to: LockScreen.self)()
    }

    /// The window server takes the cursor only from the app in front,
    /// unless the app's connection lets it set the cursor from behind:
    /// the cursor then changes as the pointer crosses a Linux screen's
    /// edge, whichever app is in front.
    static func setCursorFromBehind() {
        guard let connection,
              let set = symbol("CGSSetConnectionProperty", as: SetConnectionProperty.self) else { return }
        _ = set(connection, connection, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }
}
