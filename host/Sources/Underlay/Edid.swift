// The EDIDs of the Mac's monitors, which the IORegistry holds, so that the
// guest shows a screen as the monitor it is. The built-in panel has none, and
// is shown as `builtInPanel`.
import AppKit
import IOKit

enum Edid {
    static let baseLength = 128
    private static let header: [UInt8] = [0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00]

    /// What the guest is shown of the built-in panel, as macOS has no EDID
    /// for it: made by Apple, named as macOS names it, and a digital input
    /// that names no interface, which is how the guest tells a panel built
    /// into the machine and names its connector eDP.
    static let builtInPanel: Data = {
        var block = [UInt8](repeating: 0, count: baseLength)
        block.replaceSubrange(0..<header.count, with: header)
        let apple: UInt16 = (1 << 10) | (16 << 5) | 16
        block[8] = UInt8(apple >> 8)
        block[9] = UInt8(apple & 0xFF)
        block[18] = 1
        block[19] = 4
        block[20] = 0x80
        let name = Array("Color LCD\n".utf8)
        block.replaceSubrange(72..<77, with: [0x00, 0x00, 0x00, 0xFC, 0x00])
        block.replaceSubrange(77..<90, with: name + [UInt8](repeating: 0x20, count: 13 - name.count))
        block[baseLength - 1] = 0 &- block.dropLast().reduce(0, &+)
        return Data(block)
    }()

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
    /// product and serial numbers it and the EDID both carry in bytes 8 to
    /// 15, and by the serial text of the descriptor that holds one: monitors
    /// of one model can share all of the numbers. Of monitors that share
    /// everything either one's block will do, as they are the same. The
    /// built-in panel, which has no block, is `builtInPanel`.
    static func base(of display: CGDirectDisplayID, among blocks: [Data]) -> Data? {
        let serial = serialText(of: display)
        let monitor = blocks.first { b in
            let at = { (i: Int) in UInt32(b[b.startIndex + i]) }
            return CGDisplayVendorNumber(display) == at(8) << 8 | at(9)
                && CGDisplayModelNumber(display) == at(10) | at(11) << 8
                && CGDisplaySerialNumber(display) == at(12) | at(13) << 8 | at(14) << 16 | at(15) << 24
                && (serial == nil || serial == serialText(of: b))
        }
        return monitor ?? (CGDisplayIsBuiltin(display) != 0 ? builtInPanel : nil)
    }

    /// The text of the serial number descriptor (tag 0xFF) of a base block,
    /// empty for a monitor with none.
    private static func serialText(of block: Data) -> String {
        for start in stride(from: 54, through: 108, by: 18) where block[block.startIndex + start + 3] == 0xFF {
            let text = block[(block.startIndex + start + 5)..<(block.startIndex + start + 18)]
            return String(decoding: text.prefix { $0 != 0x0A }, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        }
        return ""
    }

    private typealias InfoDictionary = @convention(c) (CGDirectDisplayID) -> Unmanaged<CFDictionary>?

    private static let infoDictionary: InfoDictionary? = {
        dlopen("/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", RTLD_NOW)
            .flatMap { dlsym($0, "CoreDisplay_DisplayCreateInfoDictionary") }
            .map { unsafeBitCast($0, to: InfoDictionary.self) }
    }()

    /// The serial number text macOS states for `display` in the registry
    /// entry of the display itself, found by the location its info names.
    /// Nil if macOS does not say.
    private static func serialText(of display: CGDirectDisplayID) -> String? {
        guard let info = infoDictionary?(display)?.takeRetainedValue() as? [String: Any],
              let location = info["IODisplayLocation"] as? String else { return nil }
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, location)
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        let attributes = IORegistryEntryCreateCFProperty(entry, "DisplayAttributes" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? [String: Any]
        return (attributes?["ProductAttributes"] as? [String: Any])?["AlphanumericSerialNumber"] as? String
    }
}
