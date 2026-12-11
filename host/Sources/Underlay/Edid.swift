// The EDIDs of the Mac's monitors, which the IORegistry holds, so that the
// guest shows a screen as the monitor it is. The built-in panel has none.
import AppKit
import IOKit

enum Edid {
    static let baseLength = 128
    private static let header: [UInt8] = [0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00]

    /// A display port's state, which carries the EDID of the monitor on it.
    private static let portClass = "IOPortTransportState"

    /// Calls `changed` on the main thread whenever a display port comes up,
    /// for as long as the watch is kept.
    final class Watch {
        private let port: IONotificationPortRef
        private var iterator: io_iterator_t = 0
        private let changed: () -> Void

        fileprivate init?(_ changed: @escaping () -> Void) {
            guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return nil }
            self.port = port
            self.changed = changed
            IONotificationPortSetDispatchQueue(port, .main)
            let me = Unmanaged.passUnretained(self).toOpaque()
            guard IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, IOServiceMatching(Edid.portClass),
                                                   { me, iterator in
                guard let me else { return }
                let watch = Unmanaged<Watch>.fromOpaque(me).takeUnretainedValue()
                if watch.drain() { watch.changed() }
            }, me, &iterator) == KERN_SUCCESS else {
                IONotificationPortDestroy(port)
                return nil
            }
            // The ports already up; draining arms the notification.
            _ = drain()
        }

        deinit {
            IOObjectRelease(iterator)
            IONotificationPortDestroy(port)
        }

        /// Releases the ports that came; true if there were any.
        private func drain() -> Bool {
            var any = false
            while case let entry = IOIteratorNext(iterator), entry != 0 {
                IOObjectRelease(entry)
                any = true
            }
            return any
        }
    }

    static func watch(_ changed: @escaping () -> Void) -> Watch? { Watch(changed) }

    /// The base block of each EDID the registry holds now. A monitor shows
    /// up more than once; the copies are the same.
    static func connected() -> [Data] {
        var iterator: io_iterator_t = 0
        guard IORegistryCreateIterator(kIOMainPortDefault, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively),
                                       &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var blocks: [Data] = []
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            guard let property = IORegistryEntryCreateCFProperty(entry, "EDID" as CFString, kCFAllocatorDefault, 0),
                  let edid = property.takeRetainedValue() as? Data, edid.count >= baseLength,
                  edid.prefix(header.count).elementsEqual(header) else { continue }
            let block = edid.prefix(baseLength)
            if !blocks.contains(block) { blocks.append(Data(block)) }
        }
        return blocks
    }

    /// The base block of the monitor behind `display`, by the manufacturer,
    /// product and serial number it and the EDID both carry in bytes 8 to
    /// 15. Of identical monitors either one's will do.
    static func base(of display: CGDirectDisplayID, among blocks: [Data]) -> Data? {
        blocks.first { b in
            let at = { (i: Int) in UInt32(b[b.startIndex + i]) }
            return CGDisplayVendorNumber(display) == at(8) << 8 | at(9)
                && CGDisplayModelNumber(display) == at(10) | at(11) << 8
                && CGDisplaySerialNumber(display) == at(12) | at(13) << 8 | at(14) << 16 | at(15) << 24
        }
    }
}
