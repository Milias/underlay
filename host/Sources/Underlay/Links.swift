// The Mac's links, opened in Linux: Underlay is the Mac's default browser
// and hands each web address to the guest's agent (`open-url`, a bridge
// topic), whose helper in the desktop session opens it there. An address
// on a domain kept on the Mac, or any while Linux cannot take it, opens in
// the browser that was the default before Underlay, and so does one Linux
// sends back (`open-url-unopened`).
import AppKit

enum Links {
    private static let enabledKey = "linksInLinux"
    private static let browserKey = "macBrowser"
    private static let stayingKey = "linksStayingOnMac"
    private static let webSchemes = ["http", "https"]

    /// Whether the guest's agent is there to take a link, on the main queue.
    static var guestReady = false
    private static var sentToGuest: Set<String> = []

    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: enabledKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: enabledKey)
            newValue ? becomeDefaultBrowser() : restoreDefaultBrowser()
        }
    }

    /// The bundle identifier of the browser that was the default before.
    static var macBrowser: String? { UserDefaults.standard.string(forKey: browserKey) }

    /// Domains whose addresses, and their subdomains', open on the Mac.
    static var stayingOnMac: [String] {
        get { UserDefaults.standard.stringArray(forKey: stayingKey) ?? ["zoom.us"] }
        set { UserDefaults.standard.set(newValue, forKey: stayingKey) }
    }

    static func open(_ url: URL) {
        guard enabled, guestReady, !staysOnMac(url) else {
            openOnMac(url)
            return
        }
        sentToGuest.insert(url.absoluteString)
        Bridge.post("open-url", [url.absoluteString])
    }

    /// A link Linux could not open: on the Mac, if it is one the app sent.
    static func unopened(_ address: String) {
        guard sentToGuest.remove(address) != nil, let url = URL(string: address) else { return }
        openOnMac(url)
    }

    static func guestGone() {
        guestReady = false
        sentToGuest.removeAll()
    }

    private static func staysOnMac(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return true }
        return stayingOnMac.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    private static func openOnMac(_ url: URL) {
        guard let id = macBrowser, let browser = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else {
            NSLog("Underlay: no Mac browser to open a link in")
            return
        }
        NSWorkspace.shared.open([url], withApplicationAt: browser, configuration: NSWorkspace.OpenConfiguration())
    }

    private static func becomeDefaultBrowser() {
        let current = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!)
        if let id = current.flatMap({ Bundle(url: $0)?.bundleIdentifier }), id != Bundle.main.bundleIdentifier {
            UserDefaults.standard.set(id, forKey: browserKey)
        }
        setDefaultBrowser(Bundle.main.bundleURL)
    }

    private static func restoreDefaultBrowser() {
        guard let id = macBrowser, let browser = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return }
        setDefaultBrowser(browser)
    }

    private static func setDefaultBrowser(_ app: URL) {
        for scheme in webSchemes {
            NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: scheme) { error in
                if let error { NSLog("Underlay: the default browser for %@: %@", scheme, error.localizedDescription) }
            }
        }
    }
}
