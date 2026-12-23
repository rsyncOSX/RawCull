@testable import RawCull
import SwiftUI
import Testing

@MainActor
@Suite("Thumbnail keyboard routing")
struct ThumbnailKeyboardRoutingTests {
    @Test(arguments: ["k", "K", "b", "B", "u", "U", "\r", "\u{1b}"])
    func `burst commands have one owner`(_ key: String) {
        var commands: [String] = []
        let consumed = ThumbnailKeyboardRouting.handleBurstCommand(
            key, showsBurstGroups: true,
            perform: { commands.append($0); return .handled },
        )
        #expect(consumed)
        #expect(commands == [key])
    }

    @Test
    func `an unavailable burst command is still consumed`() {
        var calls = 0
        let consumed = ThumbnailKeyboardRouting.handleBurstCommand(
            "b", showsBurstGroups: true,
            perform: { _ in calls += 1; return .ignored },
        )
        #expect(consumed)
        #expect(calls == 1)
        #expect(ThumbnailKeyboardRouting.handleBurstCommand("k", showsBurstGroups: true, perform: nil))
    }

    @Test(arguments: ["k", "b", "u", "\r", "\u{1b}"])
    func `ordinary grid preserves existing shortcuts`(_ key: String) {
        var called = false
        #expect(!ThumbnailKeyboardRouting.handleBurstCommand(
            key, showsBurstGroups: false,
            perform: { _ in called = true; return .handled },
        ))
        #expect(!called)
    }

    @Test(arguments: ["r", "R", "1", "2", "3", "4", "5", "x", "p", "t", "z", ""])
    func `unrelated keys continue to existing handlers`(_ key: String) {
        var called = false
        #expect(!ThumbnailKeyboardRouting.handleBurstCommand(
            key, showsBurstGroups: true,
            perform: { _ in called = true; return .handled },
        ))
        #expect(!called)
    }
}
