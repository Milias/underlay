import AppKit
import Carbon.HIToolbox
import Testing
@testable import Underlay

@Test @MainActor func backgroundChordsRunTheirCommandOncePerPress() async throws {
    var keys = [UInt16]()
    let tap = KeyTap(target: { nil }, chord: { keys.append($0.keyCode); return true })
    func press(_ code: Int, repeating: Bool = false) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: [.control, .option, .command], timestamp: 0, windowNumber: 0,
            context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: repeating, keyCode: UInt16(code)))
    }
    #expect(!tap.backgroundShortcut(try press(kVK_ANSI_Q)))
    #expect(tap.backgroundShortcut(try press(kVK_ANSI_H)))
    #expect(tap.backgroundShortcut(try press(kVK_ANSI_H, repeating: true)))
    #expect(tap.backgroundShortcut(try press(kVK_ANSI_U)))
    await withCheckedContinuation { continuation in
        DispatchQueue.main.async { continuation.resume() }
    }
    #expect(keys == [UInt16(kVK_ANSI_H), UInt16(kVK_ANSI_U)])
}
