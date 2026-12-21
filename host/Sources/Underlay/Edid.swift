import AppKit
import IOKit

enum Edid {
    static let baseLength = 128

    private static let header: [UInt8] = [0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00]
    private static let manufacturerOffset = 8
    private static let productOffset = 10
    private static let serialOffset = 12
    private static let versionOffset = 18
    private static let videoInputOffset = 20
    private static let descriptorsOffset = 54
    private static let descriptorLength = 18
    private static let descriptorCount = 4
    private static let descriptorTextOffset = 5
    private static let serialTextTag: UInt8 = 0xFF
    private static let nameTag: UInt8 = 0xFC
    private static let digitalInputWithoutInterface: UInt8 = 0x80
    private static let portClass = "IOPortTransportState"

    struct Identity: Equatable {
        let vendor: UInt32
        let model: UInt32
        let serial: UInt32

        init(display: CGDirectDisplayID) {
            vendor = CGDisplayVendorNumber(display)
            model = CGDisplayModelNumber(display)
            serial = CGDisplaySerialNumber(display)
        }

        init(block: [UInt8]) {
            vendor = UInt32(block[Edid.manufacturerOffset]) << 8 | UInt32(block[Edid.manufacturerOffset + 1])
            model = Edid.littleEndian(block, at: Edid.productOffset, count: 2)
            serial = Edid.littleEndian(block, at: Edid.serialOffset, count: 4)
        }
    }

    static let builtInPanel: Data = {
        var block = [UInt8](repeating: 0, count: baseLength)
        block.replaceSubrange(0..<header.count, with: header)
        let apple: UInt16 = 1 << 10 | 16 << 5 | 16
        block[manufacturerOffset] = UInt8(apple >> 8)
        block[manufacturerOffset + 1] = UInt8(apple & 0xFF)
        block[versionOffset] = 1
        block[versionOffset + 1] = 4
        block[videoInputOffset] = digitalInputWithoutInterface
        let nameStart = descriptorsOffset + descriptorLength
        let text = Array("Color LCD\n".utf8)
        let textLength = descriptorLength - descriptorTextOffset
        block.replaceSubrange(nameStart + 3..<nameStart + 5, with: [nameTag, 0x00])
        block.replaceSubrange(nameStart + descriptorTextOffset..<nameStart + descriptorLength,
                              with: text + [UInt8](repeating: 0x20, count: textLength - text.count))
        block[baseLength - 1] = 0 &- block.dropLast().reduce(0, &+)
        return Data(block)
    }()

    final class Watch {
        private let port: IONotificationPortRef
        private var iterator: io_iterator_t = 0
        private let changed: () -> Void

        fileprivate init?(_ changed: @escaping () -> Void) {
            guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return nil }
            self.port = port
            self.changed = changed
            IONotificationPortSetDispatchQueue(port, .main)
            let context = Unmanaged.passUnretained(self).toOpaque()
            let matching = IOServiceMatching(Edid.portClass)
            guard IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, matching, { context, iterator in
                guard let context else { return }
                let watch = Unmanaged<Watch>.fromOpaque(context).takeUnretainedValue()
                if watch.drain() { watch.changed() }
            }, context, &iterator) == KERN_SUCCESS else {
                IONotificationPortDestroy(port)
                return nil
            }
            _ = drain()
        }

        deinit {
            IOObjectRelease(iterator)
            IONotificationPortDestroy(port)
        }

        private func drain() -> Bool {
            var arrived = false
            while case let entry = IOIteratorNext(iterator), entry != 0 {
                IOObjectRelease(entry)
                arrived = true
            }
            return arrived
        }
    }

    static func watch(_ changed: @escaping () -> Void) -> Watch? { Watch(changed) }

    static func connected() -> [Data] {
        var iterator: io_iterator_t = 0
        guard IORegistryCreateIterator(kIOMainPortDefault, kIOServicePlane,
                                       IOOptionBits(kIORegistryIterateRecursively), &iterator) == KERN_SUCCESS
        else { return [] }
        defer { IOObjectRelease(iterator) }
        var blocks: [Data] = []
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            guard let property = IORegistryEntryCreateCFProperty(entry, "EDID" as CFString, kCFAllocatorDefault, 0),
                  let edid = property.takeRetainedValue() as? Data, edid.count >= baseLength,
                  edid.prefix(header.count).elementsEqual(header) else { continue }
            let block = Data(edid.prefix(baseLength))
            if !blocks.contains(block) { blocks.append(block) }
        }
        return blocks
    }

    static func base(of display: CGDirectDisplayID, among blocks: [Data]) -> Data? {
        let monitor = select(among: blocks, identity: Identity(display: display), serialText: serialText(of: display))
        return monitor ?? (CGDisplayIsBuiltin(display) != 0 ? builtInPanel : nil)
    }

    static func select(among blocks: [Data], identity: Identity, serialText: String?) -> Data? {
        blocks.first { block in
            let bytes = [UInt8](block)
            return Identity(block: bytes) == identity && (serialText == nil || serialText == Self.serialText(of: bytes))
        }
    }

    private static func littleEndian(_ block: [UInt8], at offset: Int, count: Int) -> UInt32 {
        (0..<count).reduce(0) { $0 | UInt32(block[offset + $1]) << (8 * UInt32($1)) }
    }

    private static func serialText(of block: [UInt8]) -> String {
        for descriptor in stride(from: descriptorsOffset, to: descriptorsOffset + descriptorCount * descriptorLength,
                                 by: descriptorLength) where block[descriptor + 3] == serialTextTag {
            let text = block[descriptor + descriptorTextOffset..<descriptor + descriptorLength]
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
