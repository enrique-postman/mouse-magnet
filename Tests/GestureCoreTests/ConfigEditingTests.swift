import Foundation
import Testing
@testable import GestureCore

@Suite struct ConfigEditingTests {
    /// Applies `edit` to the config in `json` and returns the resulting JSON object.
    func edit(_ json: String?, _ edit: (inout Config) -> Void) throws -> [String: Any] {
        let data = json.map { Data($0.utf8) }
        let old = try data.map(Config.decode) ?? Config()
        var new = old
        edit(&new)
        let result = try Config.applyingChanges(from: old, to: new, onto: data)
        #expect(try Config.decode(result) == new)
        return try #require(try JSONSerialization.jsonObject(with: result) as? [String: Any])
    }

    @Test func everyFieldRoundTrips() throws {
        _ = try edit(nil) {
            $0.gestureButton.onPress = .shell(command: "echo \"hi\" > /tmp/x")
            $0.gestureButton.onRelease = .openApp(name: "Safari", bundleID: nil)
            $0.gestures.enabled = true
            $0.gestures.threshold = 80
            $0.gestures.actions[.tap] = .openApp(name: nil, bundleID: "com.apple.Safari")
            $0.gestures.actions[.up] = .keystroke(key: "up", keyCode: 0x7E, modifiers: [.ctrl, .shift])
            $0.gestures.actions[.down] = .keystroke(key: "a", keyCode: 0x00, modifiers: [])
            $0.gestures.actions[.left] = .shell(command: "true")
            $0.gestures.actions[.right] = .shell(command: "false")
            $0.watchdogSeconds = 0
            $0.logLevel = .debug
        }
    }

    @Test func keepsCommentsAndUntouchedFields() throws {
        let root = try edit("""
        { "_comment": "top",
          "gestureButton": { "_note": "mine",
            "onPress": { "type": "keystroke", "key": "Page Up", "modifiers": ["command"], "_why": "scroll" } },
          "logLevel": "warn" }
        """) { $0.gestureButton.onRelease = .shell(command: "true") }
        #expect(root["_comment"] as? String == "top")
        #expect(root["logLevel"] as? String == "warn")
        #expect(root["gestures"] == nil)
        let button = try #require(root["gestureButton"] as? [String: Any])
        #expect(button["_note"] as? String == "mine")
        let press = try #require(button["onPress"] as? [String: Any])
        #expect(press["key"] as? String == "Page Up")
        #expect(press["modifiers"] as? [String] == ["command"])
        #expect(press["_why"] as? String == "scroll")
    }

    @Test func clearingAnActionWritesNull() throws {
        let root = try edit(#"{ "gestures": { "tap": { "type": "shell", "command": "true" } } }"#) {
            $0.gestures.actions[.tap] = nil
        }
        #expect((root["gestures"] as? [String: Any])?["tap"] is NSNull)
    }

    @Test func keepsEditsMadeOnDiskMeanwhile() throws {
        var new = Config()
        new.logLevel = .debug
        let result = try Config.applyingChanges(from: Config(), to: new, onto: Data(#"{ "watchdogSeconds": 60 }"#.utf8))
        let config = try Config.decode(result)
        #expect(config.watchdogSeconds == 60)
        #expect(config.logLevel == .debug)
    }

    @Test func rejectsWhatTheDaemonWouldReject() {
        func error(_ json: String? = nil, _ edit: (inout Config) -> Void) -> ConfigError? {
            var new = Config()
            edit(&new)
            do {
                _ = try Config.applyingChanges(from: Config(), to: new, onto: json.map { Data($0.utf8) })
                return nil
            } catch { return error as? ConfigError }
        }
        #expect(error { $0.gestureButton.onPress = .shell(command: "") }
            == .missingField(path: "gestureButton.onPress", field: "command"))
        #expect(error { $0.gestureButton.onPress = .keystroke(key: "", keyCode: 0, modifiers: []) }
            == .missingField(path: "gestureButton.onPress", field: "key"))
        #expect(error { $0.gestureButton.onPress = .openApp(name: "", bundleID: nil) } != nil)
        #expect(error { $0.watchdogSeconds = 5 } != nil)
        #expect(error(#"{ "typo": 1 }"#) { $0.logLevel = .debug } != nil)
    }

    @Test func keyMenuListsEveryKeyOnce() {
        let codes = KeyCodes.menu.flatMap(\.keys).map { KeyCodes.code(for: $0) }
        #expect(!codes.contains(nil))
        #expect(Set(codes).count == codes.count)
        #expect(Set(codes.compactMap { $0 }) == Set(KeyCodes.table.values))
    }
}
