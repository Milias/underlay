// The Mac's links, opened in Linux: Underlay is the Mac's default browser
// and hands each web address to the guest's agent (`open-url`, a bridge
// topic), whose helper in the desktop session opens it there. An address
// on a domain kept on the Mac opens in the application named for it, or
// in the browser that was the default before Underlay; any while Linux
// cannot take it, or one Linux sends back (`open-url-unopened`), opens in
// that browser.
import AppKit

/// A domain, and its subdomains, whose links open on the Mac: in `app`, a
/// bundle identifier, or with none in the Mac's browser.
struct KeptLink: Codable, Equatable, Identifiable {
    var id = UUID()
    var domain: String
    var app: String?

    var appName: String? {
        app.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            .map { FileManager.default.displayName(atPath: $0.path) }
    }

    func covers(host: String) -> Bool {
        let domain = domain.trimmingCharacters(in: .whitespaces).lowercased()
        return !domain.isEmpty && (host == domain || host.hasSuffix("." + domain))
    }
}

enum Links {
    private static let enabledKey = "linksInLinux"
    private static let browserKey = "macBrowser"
    private static let keptKey = "linksKeptOnMac"
    private static let webSchemes = ["http", "https"]
    private static let zoom = KeptLink(domain: "zoom.us", app: "us.zoom.xos")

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

    static var kept: [KeptLink] {
        get {
            UserDefaults.standard.data(forKey: keptKey).flatMap { try? JSONDecoder().decode([KeptLink].self, from: $0) } ?? [zoom]
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: keptKey) }
    }

    static func open(_ url: URL) {
        guard let host = url.host?.lowercased() else {
            openOnMac(url)
            return
        }
        if let rule = kept.first(where: { $0.covers(host: host) }) {
            openOnMac(url, in: rule.app)
            return
        }
        guard enabled, guestReady else {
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

    /// In the application `app` names when it is installed, otherwise in
    /// the Mac's browser.
    private static func openOnMac(_ url: URL, in app: String? = nil) {
        let installed = { (id: String) in NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) }
        guard let opener = app.flatMap(installed) ?? macBrowser.flatMap(installed) else {
            NSLog("Underlay: no Mac application to open a link in")
            return
        }
        NSWorkspace.shared.open([url], withApplicationAt: opener, configuration: NSWorkspace.OpenConfiguration())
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
