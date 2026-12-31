import Foundation

/// Writing configs, for the settings app. Edits are applied to the existing JSON
/// rather than regenerating it, so "_comment" notes, spellings such as "Page Up",
/// and anything changed on disk in the meantime survive.
extension Config {
    /// Returns `json` (nil: no file yet) with every field that differs between
    /// `old` and `new` replaced. Throws a `ConfigError` if `json` or the result is
    /// something `gesturebtn run` would reject.
    public static func applyingChanges(from old: Config, to new: Config, onto json: Data?) throws -> Data {
        var root: [String: Any] = [:]
        if let json {
            _ = try decode(json)
            root = try JSONSerialization.jsonObject(with: json) as? [String: Any] ?? [:]
        }

        func set(_ section: String, _ key: String, _ value: Any) {
            var fields = root[section] as? [String: Any] ?? [:]
            fields[key] = value
            root[section] = fields
        }

        if old.gestureButton.onPress != new.gestureButton.onPress {
            set("gestureButton", "onPress", jsonValue(new.gestureButton.onPress))
        }
        if old.gestureButton.onRelease != new.gestureButton.onRelease {
            set("gestureButton", "onRelease", jsonValue(new.gestureButton.onRelease))
        }
        if old.gestures.enabled != new.gestures.enabled { set("gestures", "enabled", new.gestures.enabled) }
        if old.gestures.threshold != new.gestures.threshold { set("gestures", "threshold", new.gestures.threshold) }
        for gesture in Gesture.allCases where old.gestures[gesture] != new.gestures[gesture] {
            set("gestures", gesture.rawValue, jsonValue(new.gestures[gesture]))
        }
        if old.watchdogSeconds != new.watchdogSeconds { root["watchdogSeconds"] = new.watchdogSeconds }
        if old.logLevel != new.logLevel { root["logLevel"] = new.logLevel.rawValue }

        var data = try JSONSerialization.data(
            withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        data.append(0x0A)
        _ = try decode(data)
        return data
    }

    /// Fields left empty are omitted, so `decode` reports them as missing.
    private static func jsonValue(_ action: Action?) -> Any {
        var fields: [String: Any]
        switch action {
        case nil:
            return NSNull()
        case .shell(let command):
            fields = ["type": "shell", "command": command]
        case .openApp(let name, let bundleID):
            fields = ["type": "openApp"]
            fields["name"] = name
            fields["bundleID"] = bundleID
        case .keystroke(let key, _, let modifiers):
            fields = ["type": "keystroke", "key": key, "modifiers": modifiers.map(\.rawValue)]
        }
        return fields.filter { ($0.value as? String)?.isEmpty != true }
    }
}
