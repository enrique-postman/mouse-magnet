import Foundation
import Testing
@testable import GestureCore

@Suite struct ConfigTests {
    func decode(_ json: String) throws -> Config {
        try Config.decode(Data(json.utf8))
    }

    func error(_ json: String) -> ConfigError? {
        do {
            _ = try decode(json)
            return nil
        } catch let e as ConfigError {
            return e
        } catch {
            Issue.record("unexpected error type: \(error)")
            return nil
        }
    }

    @Test func emptyObjectGivesDefaults() throws {
        let c = try decode("{}")
        #expect(c == Config())
        #expect(c.watchdogSeconds == 120)
        #expect(!c.gestures.enabled)
    }

    @Test func parsesPlanExample() throws {
        let c = try decode("""
        {
          "gestureButton": {
            "onPress":   { "type": "keystroke", "key": "up", "modifiers": ["ctrl"] },
            "onRelease": null
          },
          "gestures": {
            "enabled": false,
            "threshold": 50,
            "tap":   { "type": "shell", "command": "open -a 'Mission Control'" },
            "up":    { "type": "keystroke", "key": "up",    "modifiers": ["ctrl"] },
            "down":  { "type": "keystroke", "key": "down",  "modifiers": ["ctrl"] },
            "left":  { "type": "keystroke", "key": "left",  "modifiers": ["ctrl"] },
            "right": { "type": "keystroke", "key": "right", "modifiers": ["ctrl"] }
          },
          "watchdogSeconds": 120,
          "logLevel": "info"
        }
        """)
        #expect(c.gestureButton.onPress == .keystroke(key: "up", keyCode: 0x7E, modifiers: [.ctrl]))
        #expect(c.gestureButton.onRelease == nil)
        #expect(c.gestures[.tap] == .shell(command: "open -a 'Mission Control'"))
        #expect(c.gestures[.left] == .keystroke(key: "left", keyCode: 0x7B, modifiers: [.ctrl]))
        #expect(c.needsAccessibility)
    }

    @Test func parsesShippedExampleFile() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("support/config.example.json")
        let c = try Config.load(path: url.path)
        #expect(c.gestureButton.onPress != nil)
    }

    @Test func openAppAndAliases() throws {
        let c = try decode("""
        { "gestureButton": {
            "onPress": { "type": "openApp", "bundleID": "com.apple.Safari" },
            "onRelease": { "type": "keystroke", "key": "Page Up", "modifiers": ["command", "alt", "cmd"] } },
          "logLevel": "warn",
          "_comment": "ignored" }
        """)
        #expect(c.gestureButton.onPress == .openApp(name: nil, bundleID: "com.apple.Safari"))
        #expect(c.gestureButton.onRelease == .keystroke(key: "page up", keyCode: 0x74, modifiers: [.cmd, .opt]))
        #expect(c.logLevel == .warning)
    }

    @Test func activeActionsFollowGestureMode() throws {
        let c = try decode("""
        { "gestureButton": { "onPress": { "type": "keystroke", "key": "a" } },
          "gestures": { "enabled": true, "tap": { "type": "shell", "command": "true" } } }
        """)
        #expect(c.activeActions == [.shell(command: "true")])
        #expect(!c.needsAccessibility)
    }

    @Test func unknownActionType() {
        #expect(error(#"{ "gestureButton": { "onPress": { "type": "shel", "command": "x" } } }"#)
            == .unknownActionType(path: "gestureButton.onPress.type", type: "shel"))
    }

    @Test func unknownKeyName() {
        #expect(error(#"{ "gestureButton": { "onPress": { "type": "keystroke", "key": "uparrow" } } }"#)
            == .unknownKey(path: "gestureButton.onPress.key", key: "uparrow"))
    }

    @Test func unknownModifier() {
        #expect(error(#"{ "gestures": { "up": { "type": "keystroke", "key": "up", "modifiers": ["ctrl", "hyper"] } } }"#)
            == .unknownModifier(path: "gestures.up.modifiers[1]", modifier: "hyper"))
    }

    @Test func unknownField() {
        #expect(error(#"{ "gestureButton": { "onPres": null } }"#)
            == .unknownField(path: "gestureButton.onPres", allowed: ["onPress", "onRelease"]))
        #expect(error(#"{ "gestureButton": { "onPress": { "type": "shell", "command": "x", "cmd": "y" } } }"#)
            == .unknownField(path: "gestureButton.onPress.cmd", allowed: ["type", "command"]))
    }

    @Test func missingFields() {
        #expect(error(#"{ "gestureButton": { "onPress": { "command": "x" } } }"#)
            == .missingField(path: "gestureButton.onPress", field: "type"))
        #expect(error(#"{ "gestureButton": { "onPress": { "type": "shell", "command": "  " } } }"#)
            == .missingField(path: "gestureButton.onPress", field: "command"))
    }

    @Test func openAppNeedsExactlyOneTarget() {
        #expect(error(#"{ "gestureButton": { "onPress": { "type": "openApp" } } }"#)
            == .invalidValue(path: "gestureButton.onPress", message: "openApp needs exactly one of \"name\" or \"bundleID\""))
    }

    @Test func wrongTypes() {
        #expect(error(#"{ "watchdogSeconds": "120" }"#) == .invalidValue(path: "watchdogSeconds", message: "expected an integer"))
        #expect(error(#"{ "gestures": { "enabled": "yes" } }"#) == .invalidValue(path: "gestures.enabled", message: "expected true or false"))
    }

    @Test func rangeChecks() {
        #expect(error(#"{ "watchdogSeconds": 5 }"#) != nil)
        #expect(error(#"{ "gestures": { "threshold": 0 } }"#) != nil)
        #expect(error(#"{ "logLevel": "loud" }"#) != nil)
        #expect((try? decode(#"{ "watchdogSeconds": 0 }"#))?.watchdogSeconds == 0)
    }

    @Test func invalidJSON() {
        guard case .invalidJSON = error("{ not json") else {
            Issue.record("expected invalidJSON")
            return
        }
    }
}

@Suite struct KeyCodeTests {
    @Test func lookups() {
        #expect(KeyCodes.code(for: "a") == 0x00)
        #expect(KeyCodes.code(for: "A") == 0x00)
        #expect(KeyCodes.code(for: "space") == 0x31)
        #expect(KeyCodes.code(for: "Up") == 0x7E)
        #expect(KeyCodes.code(for: "page_down") == 0x79)
        #expect(KeyCodes.code(for: "esc") == 0x35)
        #expect(KeyCodes.code(for: "-") == 0x1B)
        #expect(KeyCodes.code(for: "f20") == 0x5A)
        #expect(KeyCodes.code(for: "hyper") == nil)
        #expect(KeyCodes.isArrow(0x7B))
        #expect(!KeyCodes.isArrow(0x31))
    }
}
