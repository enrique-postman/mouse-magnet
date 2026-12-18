import Foundation

public enum LogLevel: String, CaseIterable, Comparable, Sendable {
    case debug, info, warning, error

    public init?(name: String) {
        if name.lowercased() == "warn" { self = .warning; return }
        self.init(rawValue: name.lowercased())
    }

    private var rank: Int {
        switch self {
        case .debug: return 0
        case .info: return 1
        case .warning: return 2
        case .error: return 3
        }
    }

    public static func < (lhs: LogLevel, rhs: LogLevel) -> Bool { lhs.rank < rhs.rank }
}

public enum Modifier: String, CaseIterable, Equatable, Sendable {
    case cmd, ctrl, opt, shift, fn

    public init?(name: String) {
        switch name.lowercased() {
        case "cmd", "command": self = .cmd
        case "ctrl", "control": self = .ctrl
        case "opt", "option", "alt": self = .opt
        case "shift": self = .shift
        case "fn", "function": self = .fn
        default: return nil
        }
    }
}

/// Something to do when the button is pressed, released or swiped.
public enum Action: Equatable, Sendable, CustomStringConvertible {
    /// Runs with `/bin/zsh -lc <command>` (login shell, so PATH matches Terminal's).
    case shell(command: String)
    /// `open -a <name>` or `open -b <bundleID>`.
    case openApp(name: String?, bundleID: String?)
    /// Posts a key down + up. Needs the Accessibility permission.
    case keystroke(key: String, keyCode: UInt16, modifiers: [Modifier])

    public static let typeNames = ["shell", "openApp", "keystroke"]

    public var needsAccessibility: Bool {
        if case .keystroke = self { return true }
        return false
    }

    public var description: String {
        switch self {
        case .shell(let command):
            return "shell \(command)"
        case .openApp(let name, let bundleID):
            if let name { return "openApp \(name)" }
            return "openApp -b \(bundleID ?? "?")"
        case .keystroke(let key, _, let modifiers):
            return "keystroke " + (modifiers.map(\.rawValue) + [key]).joined(separator: "+")
        }
    }
}

public struct GestureButtonConfig: Equatable, Sendable {
    public var onPress: Action?
    public var onRelease: Action?

    public init(onPress: Action? = nil, onRelease: Action? = nil) {
        self.onPress = onPress
        self.onRelease = onRelease
    }
}

public struct GesturesConfig: Equatable, Sendable {
    /// When true, the button is diverted with rawXY and `gestureButton` actions are ignored.
    public var enabled = false
    /// Minimum |dx| + |dy| (raw mouse counts) for a swipe; below it's a tap.
    public var threshold = 50
    public var actions: [Gesture: Action] = [:]

    public init(enabled: Bool = false, threshold: Int = 50, actions: [Gesture: Action] = [:]) {
        self.enabled = enabled
        self.threshold = threshold
        self.actions = actions
    }

    public subscript(gesture: Gesture) -> Action? { actions[gesture] }
}

public struct Config: Equatable, Sendable {
    public var gestureButton = GestureButtonConfig()
    public var gestures = GesturesConfig()
    /// How often to check the divert is still in place. 0 disables.
    public var watchdogSeconds = 120
    public var logLevel: LogLevel = .info

    public init() {}

    public static var defaultPath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/gesturebtn/config.json").path
    }

    public var allActions: [Action] {
        [gestureButton.onPress, gestureButton.onRelease].compactMap { $0 }
            + Gesture.allCases.compactMap { gestures[$0] }
    }

    /// Actions that will actually run with this config.
    public var activeActions: [Action] {
        if gestures.enabled { return Gesture.allCases.compactMap { gestures[$0] } }
        return [gestureButton.onPress, gestureButton.onRelease].compactMap { $0 }
    }

    public var needsAccessibility: Bool { activeActions.contains { $0.needsAccessibility } }

    public static func load(path: String) throws -> Config {
        guard FileManager.default.fileExists(atPath: path) else { throw ConfigError.fileNotFound(path) }
        let data: Data
        do {
            data = try Data(contentsOf: URL(fileURLWithPath: path))
        } catch {
            throw ConfigError.unreadable(path: path, reason: error.localizedDescription)
        }
        return try decode(data)
    }

    public static func decode(_ data: Data) throws -> Config {
        do {
            return try JSONDecoder().decode(Config.self, from: data)
        } catch let error as ConfigError {
            throw error
        } catch DecodingError.typeMismatch(let type, let ctx) {
            throw ConfigError.invalidValue(path: configPath(ctx.codingPath), message: "expected \(typeName(type))")
        } catch DecodingError.valueNotFound(let type, let ctx) {
            throw ConfigError.invalidValue(path: configPath(ctx.codingPath), message: "expected \(typeName(type)), got null")
        } catch DecodingError.keyNotFound(let key, let ctx) {
            throw ConfigError.missingField(path: configPath(ctx.codingPath), field: key.stringValue)
        } catch DecodingError.dataCorrupted(let ctx) {
            if ctx.codingPath.isEmpty {
                let detail = (ctx.underlyingError as NSError?)?.userInfo[NSDebugDescriptionErrorKey] as? String
                throw ConfigError.invalidJSON(detail ?? ctx.debugDescription)
            }
            throw ConfigError.invalidValue(path: configPath(ctx.codingPath), message: ctx.debugDescription)
        }
    }
}

public enum ConfigError: Error, Equatable, Sendable, CustomStringConvertible {
    case fileNotFound(String)
    case unreadable(path: String, reason: String)
    case invalidJSON(String)
    case unknownField(path: String, allowed: [String])
    case missingField(path: String, field: String)
    case unknownActionType(path: String, type: String)
    case unknownKey(path: String, key: String)
    case unknownModifier(path: String, modifier: String)
    case invalidValue(path: String, message: String)

    public var description: String {
        switch self {
        case .fileNotFound(let path):
            return "config file not found: \(path)"
        case .unreadable(let path, let reason):
            return "cannot read \(path): \(reason)"
        case .invalidJSON(let detail):
            return "config is not valid JSON: \(detail)"
        case .unknownField(let path, let allowed):
            return "\(path): unknown field; expected one of \(allowed.joined(separator: ", "))"
        case .missingField(let path, let field):
            return "\(path): missing required field \"\(field)\""
        case .unknownActionType(let path, let type):
            return "\(path): unknown action type \"\(type)\"; expected one of \(Action.typeNames.joined(separator: ", "))"
        case .unknownKey(let path, let key):
            return "\(path): unknown key name \"\(key)\" (examples: a, 1, space, return, escape, up, f5)"
        case .unknownModifier(let path, let modifier):
            return "\(path): unknown modifier \"\(modifier)\"; expected one of \(Modifier.allCases.map(\.rawValue).joined(separator: ", "))"
        case .invalidValue(let path, let message):
            return "\(path): \(message)"
        }
    }
}

// MARK: - Decoding

/// Fields starting with "_" are ignored, so a config can carry "_comment" notes.
struct AnyKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { stringValue = string }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

func configPath(_ codingPath: [CodingKey], _ last: String? = nil) -> String {
    var parts: [String] = []
    for key in codingPath {
        if let i = key.intValue {
            parts[parts.count - 1] += "[\(i)]"
        } else {
            parts.append(key.stringValue)
        }
    }
    if let last { parts.append(last) }
    return parts.isEmpty ? "(top level)" : parts.joined(separator: ".")
}

private func typeName(_ type: Any.Type) -> String {
    switch type {
    case is String.Type: return "a string"
    case is Int.Type: return "an integer"
    case is Bool.Type: return "true or false"
    case is [String].Type: return "a list of strings"
    default: return "an object"
    }
}

extension KeyedDecodingContainer where Key == AnyKey {
    func rejectUnknownFields(_ allowed: [String]) throws {
        for key in allKeys where !key.stringValue.hasPrefix("_") && !allowed.contains(key.stringValue) {
            throw ConfigError.unknownField(path: configPath(codingPath, key.stringValue), allowed: allowed)
        }
    }

    func optional<T: Decodable>(_ key: String, _ type: T.Type = T.self) throws -> T? {
        try decodeIfPresent(T.self, forKey: AnyKey(key))
    }
}

extension Action: Decodable {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        guard let type = try c.optional("type", String.self) else {
            throw ConfigError.missingField(path: configPath(c.codingPath), field: "type")
        }
        switch type {
        case "shell":
            try c.rejectUnknownFields(["type", "command"])
            guard let command = try c.optional("command", String.self),
                  !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw ConfigError.missingField(path: configPath(c.codingPath), field: "command") }
            self = .shell(command: command)

        case "openApp":
            try c.rejectUnknownFields(["type", "name", "bundleID"])
            let name = try c.optional("name", String.self)
            let bundleID = try c.optional("bundleID", String.self)
            guard (name == nil) != (bundleID == nil) else {
                throw ConfigError.invalidValue(path: configPath(c.codingPath), message: "openApp needs exactly one of \"name\" or \"bundleID\"")
            }
            self = .openApp(name: name, bundleID: bundleID)

        case "keystroke":
            try c.rejectUnknownFields(["type", "key", "modifiers"])
            guard let key = try c.optional("key", String.self) else {
                throw ConfigError.missingField(path: configPath(c.codingPath), field: "key")
            }
            guard let code = KeyCodes.code(for: key) else {
                throw ConfigError.unknownKey(path: configPath(c.codingPath, "key"), key: key)
            }
            var modifiers: [Modifier] = []
            for (i, name) in (try c.optional("modifiers", [String].self) ?? []).enumerated() {
                guard let m = Modifier(name: name) else {
                    throw ConfigError.unknownModifier(path: configPath(c.codingPath, "modifiers[\(i)]"), modifier: name)
                }
                if !modifiers.contains(m) { modifiers.append(m) }
            }
            self = .keystroke(key: key.lowercased(), keyCode: code, modifiers: modifiers)

        default:
            throw ConfigError.unknownActionType(path: configPath(c.codingPath, "type"), type: type)
        }
    }
}

extension GestureButtonConfig: Decodable {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        try c.rejectUnknownFields(["onPress", "onRelease"])
        self.init(onPress: try c.optional("onPress"), onRelease: try c.optional("onRelease"))
    }
}

extension GesturesConfig: Decodable {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        try c.rejectUnknownFields(["enabled", "threshold"] + Gesture.allCases.map(\.rawValue))
        self.init()
        enabled = try c.optional("enabled") ?? false
        threshold = try c.optional("threshold") ?? 50
        guard threshold > 0 else {
            throw ConfigError.invalidValue(path: configPath(c.codingPath, "threshold"), message: "must be greater than 0")
        }
        for gesture in Gesture.allCases {
            if let action = try c.optional(gesture.rawValue, Action.self) {
                actions[gesture] = action
            }
        }
    }
}

extension Config: Decodable {
    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: AnyKey.self)
        try c.rejectUnknownFields(["gestureButton", "gestures", "watchdogSeconds", "logLevel"])
        gestureButton = try c.optional("gestureButton") ?? GestureButtonConfig()
        gestures = try c.optional("gestures") ?? GesturesConfig()
        if let seconds = try c.optional("watchdogSeconds", Int.self) {
            guard seconds == 0 || (10...86_400).contains(seconds) else {
                throw ConfigError.invalidValue(path: "watchdogSeconds", message: "must be 0 (off) or between 10 and 86400")
            }
            watchdogSeconds = seconds
        }
        if let level = try c.optional("logLevel", String.self) {
            guard let parsed = LogLevel(name: level) else {
                throw ConfigError.invalidValue(path: "logLevel", message: "expected one of \(LogLevel.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            logLevel = parsed
        }
    }
}
