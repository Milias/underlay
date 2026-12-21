import Foundation
import Testing
@testable import Underlay

private func block(vendor: [UInt8], product: [UInt8], serial: [UInt8], serialText: String) -> Data {
    var bytes = [UInt8](repeating: 0, count: Edid.baseLength)
    bytes.replaceSubrange(8..<10, with: vendor)
    bytes.replaceSubrange(10..<12, with: product)
    bytes.replaceSubrange(12..<16, with: serial)
    let text = Array((serialText + "\n").utf8)
    bytes.replaceSubrange(54 + 3..<54 + 5, with: [0xFF, 0x00])
    bytes.replaceSubrange(54 + 5..<54 + 5 + text.count, with: text)
    return Data(bytes)
}

@Test func monitorsOfOneModelAreToldApartBySerialText() {
    let first = block(vendor: [0x05, 0xE3], product: [0x01, 0x02], serial: [1, 0, 0, 0], serialText: "AAA111")
    let second = block(vendor: [0x05, 0xE3], product: [0x01, 0x02], serial: [1, 0, 0, 0], serialText: "BBB222")
    let identity = Edid.Identity(block: [UInt8](first))
    #expect(identity.vendor == 0x05E3 && identity.model == 0x0201 && identity.serial == 1)
    #expect(Edid.select(among: [first, second], identity: identity, serialText: "BBB222") == second)
    #expect(Edid.select(among: [first, second], identity: identity, serialText: "AAA111") == first)
    #expect(Edid.select(among: [first, second], identity: identity, serialText: "CCC333") == nil)
}

@Test func builtInPanelIsAValidDigitalInputWithNoInterface() {
    let panel = [UInt8](Edid.builtInPanel)
    #expect(panel.count == Edid.baseLength)
    #expect(panel.reduce(0, &+) == 0)
    #expect(panel[20] & 0xF0 == 0x80)
    #expect(String(decoding: panel[77..<87], as: UTF8.self) == "Color LCD\n")
}

@Test func displayArgumentCarriesTheMonitorsEdid() {
    var mode = ScreenMode(width: 3840, height: 2160, hz: 60, widthMM: 700, heightMM: 400)
    mode.edid = Data([0x00, 0xFF, 0x0A])
    #expect(mode.arg == "3840x2160@60/700x400,edid=00ff0a")
}
