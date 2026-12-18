import AppKit
import SQLite3

final class MacNotices {
    private static let database = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Group Containers/group.com.apple.usernoted/db2/db")
    private static let deliveredSince = """
        select app.identifier, record.data, record.delivered_date from record
        join app on app.app_id = record.app_id
        where record.delivered_date > ? order by record.delivered_date
        """

    private var connection: OpaquePointer?
    private var newestDelivered = Date().timeIntervalSinceReferenceDate
    private var logWatch: DispatchSourceFileSystemObject?
    private var icons: [String: Data] = [:]

    func start() {
        guard sqlite3_open_v2(Self.database.path, &connection, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            NSLog("Underlay: Mac notifications stay on the Mac without Full Disk Access: %@", databaseError)
            return
        }
        watchLog()
    }

    private var databaseError: String { String(cString: sqlite3_errmsg(connection)) }

    private func watchLog() {
        let log = Self.database.path + "-wal"
        let descriptor = open(log, O_EVTONLY)
        guard descriptor >= 0 else {
            NSLog("Underlay: Mac notifications: watching %@: %@", log, String(cString: strerror(errno)))
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor,
                                                               eventMask: [.write, .delete, .rename], queue: .main)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            if !source.data.isDisjoint(with: [.delete, .rename]) {
                source.cancel()
                watchLog()
            }
            forwardDelivered()
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        logWatch = source
    }

    private func forwardDelivered() {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, Self.deliveredSince, -1, &statement, nil) == SQLITE_OK else {
            NSLog("Underlay: Mac notifications: %@", databaseError)
            return
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_double(statement, 1, newestDelivered)
        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            newestDelivered = sqlite3_column_double(statement, 2)
            if let notice = DeliveredNotice(statement) {
                Bridge.post("mac-notice", [notice.app, notice.title, notice.body, notice.bundle], then: icon(of: notice))
            }
            step = sqlite3_step(statement)
        }
        if step != SQLITE_DONE { NSLog("Underlay: Mac notifications: %@", databaseError) }
    }

    private func icon(of notice: DeliveredNotice) -> Data {
        if let icon = icons[notice.bundle] { return icon }
        let icon = notice.application.flatMap(MacApps.icon(of:)) ?? Data()
        icons[notice.bundle] = icon
        return icon
    }
}

private struct DeliveredNotice {
    let bundle: String
    let application: URL?
    let app: String
    let title: String
    let body: String

    init?(_ row: OpaquePointer?) {
        guard let identifier = sqlite3_column_text(row, 0).map({ String(cString: $0) }),
              identifier != Bundle.main.bundleIdentifier else { return nil }
        let record = sqlite3_column_blob(row, 1).map { Data(bytes: $0, count: Int(sqlite3_column_bytes(row, 1))) }
        guard let record,
              let plist = try? PropertyListSerialization.propertyList(from: record, format: nil) as? [String: Any],
              let request = plist["req"] as? [String: Any] else {
            NSLog("Underlay: Mac notifications: an unreadable record from %@", identifier)
            return nil
        }
        let text = { (key: String) in request[key] as? String ?? "" }
        bundle = identifier
        application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier)
        app = application.map(MacApps.name(of:)) ?? identifier
        title = text("titl")
        body = [text("subt"), text("body")].filter { !$0.isEmpty }.joined(separator: "\n")
    }
}
