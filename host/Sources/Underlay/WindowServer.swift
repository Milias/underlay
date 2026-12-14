// The window server's private calls, for what macOS has no public call for.
import AppKit

enum WindowServer {
    private typealias LockScreen = @convention(c) () -> Int32

    /// Locks the Mac, as macOS's Ctrl-Cmd-Q does.
    static func lockScreen() {
        guard let login = dlopen("/System/Library/PrivateFrameworks/login.framework/login", RTLD_NOW),
              let lock = dlsym(login, "SACLockScreenImmediate") else {
            return NSLog("Underlay: the lock screen call is missing")
        }
        _ = unsafeBitCast(lock, to: LockScreen.self)()
    }
}
